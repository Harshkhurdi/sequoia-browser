import AppKit
import SwiftUI
import XCTest
@testable import SequoiaBrowser

@MainActor
final class Phase3ControlsUITests: XCTestCase {

    // MARK: - FindBarView Honest Match States (nil / Found / No match)

    func testFindBarViewRendersHonestMatchStatesInDarkAndLightModes() {
        let engine = BrowserEngine(runtime: RuntimeEnvironment.detect())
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
        let engine = BrowserEngine(runtime: RuntimeEnvironment.detect())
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
        let engine = BrowserEngine(runtime: RuntimeEnvironment.detect())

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
        let engine = BrowserEngine(runtime: RuntimeEnvironment.detect())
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
