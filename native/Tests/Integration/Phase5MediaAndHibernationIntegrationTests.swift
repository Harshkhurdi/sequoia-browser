import AppKit
import Foundation
import Observation
import QuartzCore
import SwiftUI
import WebKit
import XCTest
@testable import SequoiaBrowser

@MainActor
@Observable
private final class Phase5ShellHostState {
    var isCommandPalettePresented: Bool = false
    var commandPaletteOpensInNewTab: Bool = false
    var isSettingsPresented: Bool = false
    var isMusicPresented: Bool = false
    var addressFocusRequestID: UUID = UUID()
}

@MainActor
private struct Phase5ShellTestHostView: View {
    let engine: BrowserEngine
    let musicController: MusicController
    @Bindable var hostState: Phase5ShellHostState

    var body: some View {
        BrowserShellView(
            engine: engine,
            isCommandPalettePresented: $hostState.isCommandPalettePresented,
            commandPaletteOpensInNewTab: $hostState.commandPaletteOpensInNewTab,
            isSettingsPresented: $hostState.isSettingsPresented,
            musicController: musicController,
            isMusicPresented: $hostState.isMusicPresented,
            addressFocusRequestID: hostState.addressFocusRequestID
        ) {
            EmptyView()
        }
    }
}

@MainActor
final class Phase5MediaAndHibernationIntegrationTests: XCTestCase {
    private var fixtures: FixtureEnvironment!
    private var testWindow: NSWindow?
    private var containerView: WebViewContainerView?
    private var shellHostingView: NSHostingView<Phase5ShellTestHostView>?
    private var shellHostState: Phase5ShellHostState?
    private var activeEngines: [BrowserEngine] = []
    private var trackedMusicControllers: [MusicController] = []
    private var trackedDatabases: [BrowserDatabase] = []
    private var disposableSpaceIDs: [UUID] = []
    private var temporaryDirectories: [URL] = []

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try await FixtureEnvironment.resolve()
        try await fixtures.resetAll()
        activeEngines = []
        trackedMusicControllers = []
        trackedDatabases = []
        disposableSpaceIDs = []
        temporaryDirectories = []

        let container = WebViewContainerView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768))
        let window = NSWindow(
            contentRect: NSRect(x: -2400, y: -2400, width: 1024, height: 768),
            styleMask: [.titled, .closable, .resizable],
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
        shellHostingView = nil
        shellHostState = nil

        // Step 2: Shut down all tracked MusicControllers cleanly.
        var controllersToShutdown = trackedMusicControllers
        trackedMusicControllers.removeAll()
        for controller in controllersToShutdown {
            controller.shutdown()
        }

        // Step 3: Shut down engines, close SQLite pools via engine storage, and remove tracked WebKit stores.
        var enginesToTeardown = activeEngines
        activeEngines.removeAll()
        for engine in enginesToTeardown {
            engine.onWebMediaSnapshot = nil
            engine.onWebMediaCleared = nil
            for spaceID in disposableSpaceIDs {
                await engine.clearWebsiteData(for: .space(spaceID))
            }
            await engine.shutdownAndCloseStorage()
            await engine.registry.removeAllTrackedPersistentStores()
        }

        // Step 4: Remove any remaining disposable WKWebsiteDataStore identifiers.
        await drainMainRunLoop(milliseconds: 50)
        for spaceID in disposableSpaceIDs {
            try? await WKWebsiteDataStore.remove(forIdentifier: spaceID)
        }
        disposableSpaceIDs.removeAll()

        // Step 5: Explicitly close every tracked BrowserDatabase.
        var databasesToClose = trackedDatabases
        trackedDatabases.removeAll()
        for db in databasesToClose {
            try? await db.closeStorage()
        }

        // Step 6: Release strong references and drain RunLoop so ARC & SQLite vnodes release completely.
        controllersToShutdown.removeAll()
        enginesToTeardown.removeAll()
        databasesToClose.removeAll()
        await drainMainRunLoop(milliseconds: 50)

        // Step 7: Only after all SQLite pools & WebKit resources are closed, remove temp directories.
        for dir in temporaryDirectories {
            try? FileManager.default.removeItem(at: dir)
        }
        temporaryDirectories.removeAll()

        fixtures?.tearDown()
        fixtures = nil
        try await super.tearDown()
    }

    // MARK: - Test 1: Isolated Media Bridge Controls Real HTML5 Audio Without Leaking Page Globals

    func testIsolatedMediaBridgeControlsRealHTMLAudioWithoutLeakingPageGlobals() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p5-media-bridge")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let db = try makeTrackedDatabase(at: dbURL)

        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let (engine, music) = makeWiredEngineAndMusic(spaces: spaces, activeSpaceID: spaceID, storage: db)
        await engine.persistSessionNow()

        let audioURL = fixtures.originA.url(for: "/phase5/audio-page")
        let tabID = engine.activeTabID
        engine.navigate(input: audioURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/phase5/audio-page")

        let webView = try XCTUnwrap(engine.activeWebView)

        // 1. Strict WKContentWorld isolation: main page world must NEVER see __sequoiaMediaBridgeControl.
        let bridgeTypeInPageWorld = try await evaluateString(
            "typeof window.__sequoiaMediaBridgeControl",
            in: webView
        )
        XCTAssertEqual(bridgeTypeInPageWorld, "undefined", "Media bridge must stay strictly inside isolated WKContentWorld")
        let isIsolated = try await evaluateBool("window.isMediaBridgeIsolatedFromPageWorld()", in: webView)
        XCTAssertTrue(isIsolated)

        // 2. Start HTML5 <audio> playback and wait for validated WebMediaSnapshot in BrowserEngine & MusicController.
        let startedRaw = try await webView.callAsyncJavaScript(
            "return await window.startTestAudio();",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        XCTAssertEqual(startedRaw as? Bool, true, "HTML5 fixture audio should start cleanly")

        try await waitUntil(timeout: 8.0, description: "validated playing WebMediaSnapshot arrives in engine and MusicController") {
            guard let snap = engine.webMediaSnapshots[tabID],
                  snap.isPlaying,
                  snap.duration != nil,
                  let activeMusic = music.activeWebMedia,
                  activeMusic.tabID == tabID,
                  activeMusic.isPlaying
            else {
                return false
            }
            return true
        }

        let snapshot = try XCTUnwrap(engine.webMediaSnapshots[tabID])
        XCTAssertTrue(engine.activeTab.isPlayingAudio)
        XCTAssertEqual(snapshot.title, "Sequoia Fixture Track")
        let duration = try XCTUnwrap(snapshot.duration)
        XCTAssertEqual(duration, 2.0, accuracy: 0.3)
        XCTAssertEqual(snapshot.origin, fixtures.originA.baseURL.absoluteString.lowercased())
        XCTAssertEqual(music.activeWebMedia?.tabID, tabID)
        XCTAssertTrue(music.isPlaying)
        XCTAssertTrue(music.isNowPlayingPublished)
        XCTAssertEqual(music.lastPublishedNowPlayingTitle, "Sequoia Fixture Track")

        // 3. Dispatch native .pause -> verify real DOM <audio>.paused becomes true and snapshot reflects paused.
        engine.sendMediaCommand(.pause, to: tabID)
        try await waitUntilAsync(timeout: 5.0, description: "native .pause pauses DOM <audio> and updates snapshot") {
            let domPaused = try await self.evaluateBool("document.getElementById('player').paused === true", in: webView)
            let snapPaused = engine.webMediaSnapshots[tabID]?.isPlaying == false
            return domPaused && snapPaused && !engine.activeTab.isPlayingAudio
        }

        // 4. Dispatch native .play -> verify real DOM <audio>.paused becomes false and snapshot reflects playing.
        engine.sendMediaCommand(.play, to: tabID)
        try await waitUntilAsync(timeout: 5.0, description: "native .play resumes DOM <audio> and updates snapshot") {
            let domPlaying = try await self.evaluateBool("document.getElementById('player').paused === false", in: webView)
            let snapPlaying = engine.webMediaSnapshots[tabID]?.isPlaying == true
            return domPlaying && snapPlaying && engine.activeTab.isPlayingAudio
        }

        // 5. Dispatch native .setMuted(false) and engine.toggleMute(tabID:) -> verify real DOM <audio>.muted toggles.
        engine.sendMediaCommand(.setMuted(false), to: tabID)
        try await waitUntilAsync(timeout: 5.0, description: "native .setMuted(false) unmutes DOM <audio>") {
            let domUnmuted = try await self.evaluateBool("document.getElementById('player').muted === false", in: webView)
            let snapUnmuted = engine.webMediaSnapshots[tabID]?.isMuted == false
            return domUnmuted && snapUnmuted && !engine.activeTab.isMuted
        }

        engine.toggleMute(tabID: tabID)
        try await waitUntilAsync(timeout: 5.0, description: "engine.toggleMute(tabID:) mutes DOM <audio>") {
            let domMuted = try await self.evaluateBool("document.getElementById('player').muted === true", in: webView)
            let snapMuted = engine.webMediaSnapshots[tabID]?.isMuted == true
            return domMuted && snapMuted && engine.activeTab.isMuted
        }

        // 6. Navigate away to /page-a -> webMediaSnapshots[tabID] clears immediately and tab.isPlayingAudio == false.
        engine.navigate(input: fixtures.originA.url(for: "/page-a").absoluteString)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")

        try await waitUntil(timeout: 5.0, description: "web media snapshot clears upon navigating away") {
            engine.webMediaSnapshots[tabID] == nil
                && !engine.activeTab.isPlayingAudio
                && music.activeWebMedia == nil
        }
    }

    // MARK: - Test 2: Private Web Media Canary Never Publishes Now Playing or Persists to SQLite

    func testPrivateWebMediaCanaryNeverPublishesNowPlayingOrPersistsToSQLite() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p5-private-media-canary")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let db = try makeTrackedDatabase(at: dbURL)

        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let (engine, music) = makeWiredEngineAndMusic(spaces: spaces, activeSpaceID: spaceID, storage: db)
        await engine.persistSessionNow()

        let canaryTitle = "CANARY_PRIVATE_MEDIA_773"
        let privateAudioURL = fixtures.originA.url(for: "/phase5/private-audio-page")
        let privateTab = engine.openNewPrivateTab(url: privateAudioURL)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/phase5/private-audio-page")

        let privateWebView = try XCTUnwrap(engine.activeWebView)
        let startedRaw = try await privateWebView.callAsyncJavaScript(
            "return await window.startTestAudio();",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        XCTAssertEqual(startedRaw as? Bool, true)

        try await waitUntil(timeout: 8.0, description: "private web media snapshot arrives in MusicController") {
            guard let snap = engine.webMediaSnapshots[privateTab.id],
                  snap.isPlaying,
                  let activeMusic = music.activeWebMedia,
                  activeMusic.tabID == privateTab.id
            else {
                return false
            }
            return true
        }

        // Private media MUST NEVER publish to macOS Now Playing.
        XCTAssertTrue(music.activeWebMedia?.isPrivate == true)
        XCTAssertEqual(music.activeWebMedia?.title, canaryTitle)
        XCTAssertFalse(music.isNowPlayingPublished, "Private media must never publish Now Playing")
        XCTAssertNil(music.lastPublishedNowPlayingTitle, "Private media title must never appear in Now Playing")

        // Close Private session -> snapshots clear cleanly and ZERO canary traces persist in SQLite.
        engine.closeActivePrivateSession()
        await drainMainRunLoop(milliseconds: 100)
        await engine.flushPendingPersistenceWrites()
        await engine.persistSessionNow()

        XCTAssertTrue(engine.webMediaSnapshots.isEmpty, "Closing private session must clear webMediaSnapshots")
        XCTAssertNil(music.activeWebMedia)
        XCTAssertFalse(music.isNowPlayingPublished)
        XCTAssertNil(music.lastPublishedNowPlayingTitle)

        let history = try await db.listRecentHistory(spaceID: spaceID, limit: 100)
        let bookmarks = try await db.listBookmarks(spaceID: spaceID)
        let ftsHistory = try await db.searchHistory(spaceID: spaceID, query: canaryTitle, limit: 20)
        let ftsBookmarks = try await db.searchBookmarks(spaceID: spaceID, query: canaryTitle, limit: 20)
        let snapshot = try await db.loadSessionSnapshot()

        XCTAssertFalse(history.contains(where: { $0.title.contains(canaryTitle) || $0.url.contains("private-audio-page") }))
        XCTAssertFalse(bookmarks.contains(where: { $0.title.contains(canaryTitle) }))
        XCTAssertTrue(ftsHistory.isEmpty)
        XCTAssertTrue(ftsBookmarks.isEmpty)
        XCTAssertFalse((snapshot?.savedTabs ?? []).contains(where: { $0.title.contains(canaryTitle) }))

        let sqliteFiles = [
            dbURL,
            URL(fileURLWithPath: dbURL.path + "-wal"),
            URL(fileURLWithPath: dbURL.path + "-shm"),
        ]
        for fileURL in sqliteFiles where FileManager.default.fileExists(atPath: fileURL.path) {
            let rawBytes = try Data(contentsOf: fileURL)
            XCTAssertNil(
                rawBytes.range(of: Data(canaryTitle.utf8)),
                "Private media canary leaked into \(fileURL.lastPathComponent)"
            )
            XCTAssertNil(
                rawBytes.range(of: Data("private-audio-page".utf8)),
                "Private media URL path leaked into \(fileURL.lastPathComponent)"
            )
        }
    }

    // MARK: - Test 3: Web Media & MusicController Survive Layout Switches With Zero Reloads

    func testWebMediaAndMusicControllerSurviveLayoutSwitchesWithZeroReloads() async throws {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let (engine, music, host, window) = makeHostedShellWithMusic(
            spaces: spaces,
            activeSpaceID: spaceID
        )

        try await fixtures.originA.resetStats()
        let tabID = engine.activeTabID
        engine.navigate(input: fixtures.originA.url(for: "/phase5/audio-page").absoluteString)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/phase5/audio-page")
        await pumpShellLayout(in: host, window: window)

        let initialWebView = try XCTUnwrap(engine.activeWebView)
        let initialToken = try await evaluateString("window.__loadToken", in: initialWebView)

        let startedRaw = try await initialWebView.callAsyncJavaScript(
            "return await window.startTestAudio();",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        XCTAssertEqual(startedRaw as? Bool, true)

        try await waitUntilAsync(timeout: 8.0, description: "audio is actively playing with positive currentTime") {
            let playing = try await self.evaluateBool(
                "(function () { const p = document.getElementById('player'); return Boolean(p && !p.paused && !p.ended && p.currentTime > 0); })()",
                in: initialWebView
            )
            return playing
                && engine.webMediaSnapshots[tabID]?.isPlaying == true
                && music.activeWebMedia?.tabID == tabID
                && music.isPlaying
        }

        // Cycle verticalSidebar -> compactTop -> classicTop -> verticalSidebar.
        let architectures: [TabArchitecture] = [.compactTop, .classicTop, .verticalSidebar]
        for arch in architectures {
            engine.setTabArchitecture(arch)
            await pumpShellLayout(in: host, window: window)
        }

        let finalWebView = try XCTUnwrap(engine.activeWebView)
        let finalToken = try await evaluateString("window.__loadToken", in: finalWebView)
        let stillPlaying = try await evaluateBool(
            "(function () { const p = document.getElementById('player'); return Boolean(p && !p.paused && !p.ended && p.currentTime > 0); })()",
            in: finalWebView
        )
        let stats = try await fixtures.originA.fetchStats()

        XCTAssertTrue(finalWebView === initialWebView, "Live WKWebView identity must stay identical across layout switches")
        XCTAssertEqual(engine.registry.loadCount(for: tabID), 1, "Layout switches must trigger zero reloads")
        XCTAssertEqual(stats.requestCount(forPath: "/phase5/audio-page"), 1)
        XCTAssertEqual(finalToken, initialToken)
        XCTAssertTrue(stillPlaying, "HTML5 audio playback must continue uninterrupted across layout transitions")
        XCTAssertEqual(engine.webMediaSnapshots[tabID]?.isPlaying, true)
        XCTAssertEqual(music.activeWebMedia?.tabID, tabID)
        XCTAssertTrue(music.isPlaying)
    }

    // MARK: - Test 4: Injected-Clock Hibernation Protects Playing Media & Evicts Verified Idle Tab

    func testInjectedClockHibernationProtectsPlayingMediaAndEvictsVerifiedIdleTab() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p5-hibernation-sweep")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let db = try makeTrackedDatabase(at: dbURL)

        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let (engine, _) = makeWiredEngineAndMusic(spaces: spaces, activeSpaceID: spaceID, storage: db)
        await engine.persistSessionNow()

        // Tab 1: Background tab actively playing HTML5 audio (/phase5/audio-page).
        let tab1ID = engine.activeTabID
        engine.navigate(input: fixtures.originA.url(for: "/phase5/audio-page").absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/phase5/audio-page")
        let tab1WebView = try XCTUnwrap(engine.activeWebView)
        let startedRaw = try await tab1WebView.callAsyncJavaScript(
            "return await window.startTestAudio({ unmuted: true });",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        XCTAssertEqual(startedRaw as? Bool, true)
        try await waitUntil(timeout: 8.0, description: "Tab 1 audible playing media snapshot recorded") {
            engine.webMediaSnapshots[tab1ID]?.isPlaying == true
                && engine.webMediaSnapshots[tab1ID]?.isMuted == false
                && engine.tabStore.tab(withID: tab1ID)?.isPlayingAudio == true
        }

        // Tab 2: Background verified-idle tab (/page-a).
        let pageAURL = fixtures.originA.url(for: "/page-a")
        let tab2 = engine.openNewTab(in: .space(spaceID), url: pageAURL, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")
        let tab2SavedTitle = engine.activeTab.title

        // Tab 3: Foreground active tab (/page-b).
        let pageBURL = fixtures.originA.url(for: "/page-b")
        let tab3 = engine.openNewTab(in: .space(spaceID), url: pageBURL, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-b")

        XCTAssertNotNil(engine.registry.existingWebView(for: tab1ID))
        XCTAssertNotNil(engine.registry.existingWebView(for: tab2.id))
        XCTAssertNotNil(engine.registry.existingWebView(for: tab3.id))
        XCTAssertEqual(
            engine.webMediaSnapshots[tab1ID]?.isPlaying,
            true,
            "Background audible Tab 1 must remain actively playing before hibernation sweep"
        )

        let futureDate = Date().addingTimeInterval(25 * 60)
        let allThreeIDs: Set<UUID> = [tab1ID, tab2.id, tab3.id]

        let evaluations = engine.evaluateTabHibernation(
            now: futureDate,
            autoEvictionEnabled: true,
            verifiedIdleTabs: allThreeIDs
        )
        let evalByID = Dictionary(uniqueKeysWithValues: evaluations.map { ($0.tabID, $0) })
        XCTAssertEqual(evalByID[tab1ID]?.isEligibleForEviction, false)
        XCTAssertTrue(evalByID[tab1ID]?.protectionReasons.contains(.playingAudioOrMedia) == true)
        XCTAssertEqual(evalByID[tab3.id]?.isEligibleForEviction, false)
        XCTAssertTrue(evalByID[tab3.id]?.protectionReasons.contains(.activeTab) == true)
        XCTAssertEqual(evalByID[tab2.id]?.isEligibleForEviction, true)

        let evictedIDs = engine.runSafeTabHibernationSweep(
            now: futureDate,
            autoEvictionEnabled: true,
            verifiedIdleTabs: allThreeIDs
        )

        XCTAssertEqual(evictedIDs, [tab2.id], "Only verified idle background Tab 2 should be evicted")

        // Tab 1 (playing media) must remain PROTECTED with live WebView.
        XCTAssertNotNil(engine.registry.existingWebView(for: tab1ID), "Playing media tab must NEVER be evicted")
        XCTAssertEqual(engine.tabStore.tab(withID: tab1ID)?.isPendingLazyLoad, false)

        // Tab 3 (active tab) must remain PROTECTED with live WebView.
        XCTAssertNotNil(engine.registry.existingWebView(for: tab3.id), "Active tab must NEVER be evicted")
        XCTAssertEqual(engine.tabStore.tab(withID: tab3.id)?.isPendingLazyLoad, false)

        // Tab 2 (verified idle background) is cleanly evicted while preserving URL & title.
        XCTAssertNil(engine.registry.existingWebView(for: tab2.id), "Evicted idle tab must release its WKWebView")
        let evictedTab2 = try XCTUnwrap(engine.tabStore.tab(withID: tab2.id))
        XCTAssertTrue(evictedTab2.isPendingLazyLoad)
        XCTAssertEqual(evictedTab2.url, pageAURL)
        XCTAssertEqual(evictedTab2.title, tab2SavedTitle)

        // Revisiting Tab 2 materializes a fresh WebView and reloads cleanly.
        engine.selectTab(id: tab2.id)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")

        XCTAssertFalse(engine.activeTab.isPendingLazyLoad)
        XCTAssertNotNil(engine.activeWebView)
        XCTAssertEqual(engine.activeTab.url, pageAURL)
    }

    // MARK: - Helpers

    private func makeTrackedDatabase(at url: URL) throws -> BrowserDatabase {
        let db = try BrowserDatabase(databaseURL: url)
        trackedDatabases.append(db)
        return db
    }

    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SequoiaPhase5Tests", isDirectory: true)
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        temporaryDirectories.append(dir)
        return dir
    }

    private func makeWiredEngineAndMusic(
        spaces: [BrowserSpace],
        activeSpaceID: UUID,
        storage: BrowserStorageManaging = NoOpBrowserStorage(),
        settings: BrowserSettings = .default
    ) -> (BrowserEngine, MusicController) {
        XCTAssertTrue(
            BrowserSpace.productionSeedIDs.isDisjoint(with: Set(spaces.map(\.id))),
            "Phase 5 tests must exclusively use disposable Space UUIDs"
        )
        for space in spaces where !disposableSpaceIDs.contains(space.id) {
            disposableSpaceIDs.append(space.id)
        }

        let testRuntime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let tabStore = TabStore(spaces: spaces, activeSpaceID: activeSpaceID)
        let engine = BrowserEngine(
            runtime: testRuntime,
            tabStore: tabStore,
            registry: WebViewRegistry(runtime: testRuntime),
            urlResolver: URLResolver(),
            commandSearch: CommandSearchEngine(),
            storage: storage,
            settings: settings
        )
        let music = MusicController(
            runtime: testRuntime,
            commandDispatcher: engine,
            enableSystemNowPlaying: false
        )
        engine.onWebMediaSnapshot = { [weak music] snapshot in
            music?.handleWebMediaSnapshot(snapshot)
        }
        engine.onWebMediaCleared = { [weak music] tabID in
            music?.clearWebMedia(for: tabID)
        }

        activeEngines.append(engine)
        trackedMusicControllers.append(music)
        return (engine, music)
    }

    private func makeHostedShellWithMusic(
        spaces: [BrowserSpace],
        activeSpaceID: UUID,
        storage: BrowserStorageManaging = NoOpBrowserStorage(),
        windowSize: NSSize = NSSize(width: 1180, height: 760)
    ) -> (BrowserEngine, MusicController, NSHostingView<Phase5ShellTestHostView>, NSWindow) {
        containerView?.detachIfCurrentlyHosting()
        testWindow?.contentView = nil
        testWindow?.close()

        let (engine, music) = makeWiredEngineAndMusic(
            spaces: spaces,
            activeSpaceID: activeSpaceID,
            storage: storage
        )
        let state = Phase5ShellHostState()
        let host = NSHostingView(
            rootView: Phase5ShellTestHostView(
                engine: engine,
                musicController: music,
                hostState: state
            )
        )
        host.frame = NSRect(origin: .zero, size: windowSize)

        let window = NSWindow(
            contentRect: NSRect(x: -2400, y: -2400, width: windowSize.width, height: windowSize.height),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()

        self.containerView = nil
        self.shellHostState = state
        self.shellHostingView = host
        self.testWindow = window

        return (engine, music, host, window)
    }

    private func attachActiveWebView(from engine: BrowserEngine) {
        containerView?.attach(engine.activeWebView)
        containerView?.layoutSubtreeIfNeeded()
    }

    private func pumpShellLayout(in hostingView: NSView, window: NSWindow) async {
        hostingView.needsLayout = true
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        await Task.yield()
        autoreleasepool {
            CATransaction.flush()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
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
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out waiting for condition: \(description)")
    }

    private func drainMainRunLoop(milliseconds: Int) async {
        let end = Date().addingTimeInterval(Double(milliseconds) / 1000.0)
        while Date() < end {
            autoreleasepool {
                CATransaction.flush()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func evaluateString(_ expression: String, in webView: WKWebView) async throws -> String {
        let result = try await webView.evaluateJavaScript(expression)
        return try XCTUnwrap(result as? String, "Expected String from JS '\(expression)', got \(String(describing: result))")
    }

    private func evaluateBool(_ expression: String, in webView: WKWebView) async throws -> Bool {
        let result = try await webView.evaluateJavaScript(expression)
        if let flag = result as? Bool {
            return flag
        }
        if let num = result as? NSNumber {
            return num.boolValue
        }
        XCTFail("Expected Bool from JS '\(expression)', got \(String(describing: result))")
        return false
    }
}
