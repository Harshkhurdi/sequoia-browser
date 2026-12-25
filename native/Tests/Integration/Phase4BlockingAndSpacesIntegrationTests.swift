import AppKit
import Foundation
import GRDB
import QuartzCore
import WebKit
import XCTest
@testable import SequoiaBrowser

@MainActor
final class Phase4BlockingAndSpacesIntegrationTests: XCTestCase {
    private var fixtures: FixtureEnvironment!
    private var testWindow: NSWindow?
    private var containerView: WebViewContainerView?
    private var activeEngines: [BrowserEngine] = []
    private var trackedDatabases: [BrowserDatabase] = []
    private var trackedContentBlockers: [ContentBlockerStore] = []
    private var disposableSpaceIDs: [UUID] = []
    private var temporaryDirectories: [URL] = []

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try await FixtureEnvironment.resolve()
        try await fixtures.resetAll()
        activeEngines = []
        trackedDatabases = []
        trackedContentBlockers = []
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

        // Step 2: Shut down engines, close SQLite pools via engine storage, and remove tracked WebKit stores.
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

        // Step 4: Explicitly close every tracked BrowserDatabase.
        var databasesToClose = trackedDatabases
        trackedDatabases.removeAll()
        for db in databasesToClose {
            try? await db.closeStorage()
        }

        // Step 5: Invalidate and remove compiled content blocker rule lists in temp stores.
        var blockersToCleanup = trackedContentBlockers
        trackedContentBlockers.removeAll()
        for store in blockersToCleanup {
            await store.invalidateAndRemoveCompiledLists()
        }

        // Step 6: Release strong references and drain RunLoop so ARC & SQLite vnodes release completely.
        enginesToTeardown.removeAll()
        databasesToClose.removeAll()
        blockersToCleanup.removeAll()
        await drainMainRunLoop(milliseconds: 50)

        // Step 7: Only after all SQLite pools & WebKit rule stores are closed, remove temp directories.
        for dir in temporaryDirectories {
            try? FileManager.default.removeItem(at: dir)
        }
        temporaryDirectories.removeAll()

        fixtures?.tearDown()
        fixtures = nil
        try await super.tearDown()
    }

    // MARK: - Test 1: Real Network & Cosmetic Blocking With Exact Request Counts & Site Pause/Resume

    func testRealNetworkAndCosmeticBlockingWithExactRequestCountsAndSitePauseResume() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p4-blocking-pause-resume")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let blockerDir = tempRoot.appendingPathComponent("ContentRuleLists", isDirectory: true)

        let db = try makeTrackedDatabase(at: dbURL)
        let blocker = makeTrackedBlockerStore(at: blockerDir)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let engine = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: spaceID,
            storage: db,
            contentBlocker: blocker
        )
        await engine.persistSessionNow()

        // Cold compile bundled sequoia-default-rules.json (128 rules, primary ruleset).
        await engine.prepareContentBlockerIfNeeded()
        XCTAssertEqual(
            engine.contentBlockerStatus,
            .active(ruleCount: 128, version: "1.0.0", usingFallback: false)
        )
        let summary = try XCTUnwrap(blocker.activeRuleSummary)
        XCTAssertEqual(summary.ruleCount, 128)
        XCTAssertFalse(summary.usingFallback)
        XCTAssertFalse(summary.compiledFromCache)

        // 1. Navigate to /phase4/blocking-page with Shields ON -> network trackers blocked before HTTP,
        //    allowed image loads, and cosmetic ad element is hidden.
        try await fixtures.resetAll()
        let blockingURL = fixtures.originA.url(for: "/phase4/blocking-page")
        engine.navigate(input: blockingURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForBlockingPageLoad(on: engine)

        let webView = try XCTUnwrap(engine.activeWebView)
        let statsProtected = try await fixtures.originA.fetchStats()
        XCTAssertGreaterThanOrEqual(
            statsProtected.requestCount(forPath: "/allowed/image.png"),
            1,
            "Allowed first-party image must load normally"
        )
        XCTAssertEqual(
            statsProtected.requestCount(forPath: "/blocked-tracker/pixel.png"),
            0,
            "Blocked tracker pixel must be stopped before hitting loopback server"
        )
        XCTAssertEqual(
            statsProtected.requestCount(forPath: "/ads/blocked-banner.js"),
            0,
            "Blocked banner script must be stopped before hitting loopback server"
        )

        let bannerTypeProtected = try await evaluateString("typeof window.__sequoiaBlockedBannerLoaded", in: webView)
        XCTAssertEqual(bannerTypeProtected, "undefined")

        let cosmeticDisplayProtected = try await evaluateString(
            "getComputedStyle(document.getElementById('cosmetic-ad')).display",
            in: webView
        )
        XCTAssertEqual(cosmeticDisplayProtected, "none", "Cosmetic rule must hide .sequoia-test-ad-box")

        let shieldProtected = engine.activeTabShieldState()
        XCTAssertTrue(shieldProtected.isApplyingToCurrentTab)
        XCTAssertFalse(shieldProtected.isSitePaused)

        // 2. Toggle site exception ON (Pause) -> triggers reload -> trackers & banner load and ad becomes visible.
        let loadIDBeforePause = try await evaluateString("document.getElementById('load-id').textContent", in: webView)
        try await fixtures.originA.resetStats()
        engine.toggleSiteProtectionForActiveTab()
        try await waitForBlockingPageLoad(on: engine, previousLoadID: loadIDBeforePause)

        let shieldPaused = engine.activeTabShieldState()
        XCTAssertTrue(shieldPaused.isSitePaused)
        XCTAssertFalse(shieldPaused.isApplyingToCurrentTab)

        let statsPaused = try await fixtures.originA.fetchStats()
        XCTAssertGreaterThanOrEqual(statsPaused.requestCount(forPath: "/allowed/image.png"), 1)
        XCTAssertGreaterThanOrEqual(
            statsPaused.requestCount(forPath: "/blocked-tracker/pixel.png"),
            1,
            "Paused site must allow tracker pixel to load"
        )
        XCTAssertGreaterThanOrEqual(
            statsPaused.requestCount(forPath: "/ads/blocked-banner.js"),
            1,
            "Paused site must allow banner script to load"
        )

        let bannerLoadedPaused = try await evaluateBool("window.__sequoiaBlockedBannerLoaded === true", in: webView)
        XCTAssertTrue(bannerLoadedPaused)
        let cosmeticDisplayPaused = try await evaluateString(
            "getComputedStyle(document.getElementById('cosmetic-ad')).display",
            in: webView
        )
        XCTAssertNotEqual(cosmeticDisplayPaused, "none", "Paused site must show cosmetic ad box")

        // 3. Toggle site exception OFF (Resume) -> triggers reload -> trackers blocked and ad hidden again.
        let loadIDBeforeResume = try await evaluateString("document.getElementById('load-id').textContent", in: webView)
        try await fixtures.originA.resetStats()
        engine.toggleSiteProtectionForActiveTab()
        try await waitForBlockingPageLoad(on: engine, previousLoadID: loadIDBeforeResume)

        let shieldResumed = engine.activeTabShieldState()
        XCTAssertFalse(shieldResumed.isSitePaused)
        XCTAssertTrue(shieldResumed.isApplyingToCurrentTab)

        let statsResumed = try await fixtures.originA.fetchStats()
        XCTAssertGreaterThanOrEqual(statsResumed.requestCount(forPath: "/allowed/image.png"), 1)
        XCTAssertEqual(
            statsResumed.requestCount(forPath: "/blocked-tracker/pixel.png"),
            0,
            "Resumed protection must block tracker pixel again"
        )
        XCTAssertEqual(
            statsResumed.requestCount(forPath: "/ads/blocked-banner.js"),
            0,
            "Resumed protection must block banner script again"
        )
        let bannerTypeResumed = try await evaluateString("typeof window.__sequoiaBlockedBannerLoaded", in: webView)
        XCTAssertEqual(bannerTypeResumed, "undefined")
        let cosmeticDisplayResumed = try await evaluateString(
            "getComputedStyle(document.getElementById('cosmetic-ad')).display",
            in: webView
        )
        XCTAssertEqual(cosmeticDisplayResumed, "none")
    }

    // MARK: - Test 2: Per-Space & Private Site Exception Isolation + Persistence Across Relaunch

    func testPerSpaceAndPrivateSiteExceptionIsolationAndPersistenceAcrossRelaunch() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p4-exception-isolation")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let blockerDir = tempRoot.appendingPathComponent("ContentRuleLists", isDirectory: true)

        let db = try makeTrackedDatabase(at: dbURL)
        let blocker = makeTrackedBlockerStore(at: blockerDir)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceAID = spaces[0].id
        let spaceBID = spaces[1].id

        let engine = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: spaceAID,
            storage: db,
            contentBlocker: blocker
        )
        await engine.prepareContentBlockerIfNeeded()
        await engine.persistSessionNow()

        let blockingURL = fixtures.originA.url(for: "/phase4/blocking-page")

        // 1. Pause shields on originA host ("127.0.0.1") inside Space A and verify persisted to SQLite.
        try await fixtures.originA.resetStats()
        engine.navigate(input: blockingURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForBlockingPageLoad(on: engine)
        let spaceAWebView = try XCTUnwrap(engine.activeWebView)
        let initialLoadID = try await evaluateString("document.getElementById('load-id').textContent", in: spaceAWebView)

        try await fixtures.originA.resetStats()
        engine.toggleSiteProtectionForActiveTab()
        try await waitForBlockingPageLoad(on: engine, previousLoadID: initialLoadID)
        await engine.flushPendingPersistenceWrites()

        let statsSpaceA = try await fixtures.originA.fetchStats()
        XCTAssertGreaterThanOrEqual(statsSpaceA.requestCount(forPath: "/blocked-tracker/pixel.png"), 1)
        let storedExceptionsA = try await db.listSiteExceptions(spaceID: spaceAID)
        XCTAssertTrue(storedExceptionsA.contains(where: { $0.host == "127.0.0.1" && $0.isProtectionDisabled }))

        // 2. Space B remains strictly protected on originA (zero cross-Space exception bleed).
        engine.selectSpace(id: spaceBID)
        try await fixtures.originA.resetStats()
        engine.navigate(input: blockingURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForBlockingPageLoad(on: engine)

        XCTAssertFalse(engine.activeTabShieldState().isSitePaused)
        let statsSpaceB = try await fixtures.originA.fetchStats()
        XCTAssertEqual(
            statsSpaceB.requestCount(forPath: "/blocked-tracker/pixel.png"),
            0,
            "Space B must remain protected even when Space A paused the same host"
        )
        XCTAssertEqual(statsSpaceB.requestCount(forPath: "/ads/blocked-banner.js"), 0)

        // 3. Private tab does NOT inherit Space A's pause; pausing in Private stays session-scoped and never persists.
        try await fixtures.originA.resetStats()
        _ = engine.openNewPrivateTab(url: blockingURL)
        attachActiveWebView(from: engine)
        try await waitForBlockingPageLoad(on: engine)

        XCTAssertFalse(engine.activeTabShieldState().isSitePaused)
        let statsPrivateInitial = try await fixtures.originA.fetchStats()
        XCTAssertEqual(
            statsPrivateInitial.requestCount(forPath: "/blocked-tracker/pixel.png"),
            0,
            "Private session must NOT inherit normal Space A pause"
        )

        let privateView = try XCTUnwrap(engine.activeWebView)
        let privateLoadID = try await evaluateString("document.getElementById('load-id').textContent", in: privateView)
        try await fixtures.originA.resetStats()
        engine.toggleSiteProtectionForActiveTab()
        try await waitForBlockingPageLoad(on: engine, previousLoadID: privateLoadID)

        XCTAssertTrue(engine.activeTabShieldState().isSitePaused)
        let statsPrivatePaused = try await fixtures.originA.fetchStats()
        XCTAssertGreaterThanOrEqual(statsPrivatePaused.requestCount(forPath: "/blocked-tracker/pixel.png"), 1)

        // Close Private session -> verify ZERO private exception persisted and new Private session starts clean.
        engine.closeActivePrivateSession()
        await drainMainRunLoop(milliseconds: 100)
        await engine.flushPendingPersistenceWrites()

        let totalDBExceptions = try await db.executeTestRead { database in
            try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM site_exceptions") ?? 0
        }
        XCTAssertEqual(totalDBExceptions, 1, "Only Space A's exception should exist in SQLite (zero private exceptions)")

        try await fixtures.originA.resetStats()
        _ = engine.openNewPrivateTab(url: blockingURL)
        attachActiveWebView(from: engine)
        try await waitForBlockingPageLoad(on: engine)

        XCTAssertFalse(engine.activeTabShieldState().isSitePaused)
        let statsFreshPrivate = try await fixtures.originA.fetchStats()
        XCTAssertEqual(
            statsFreshPrivate.requestCount(forPath: "/blocked-tracker/pixel.png"),
            0,
            "Fresh Private session must start clean with zero inherited pause"
        )
        engine.closeActivePrivateSession()
        await drainMainRunLoop(milliseconds: 50)

        // 4. Simulate relaunch: close engine + DB, reopen against same temp DB & ContentBlockerStore dir.
        engine.selectSpace(id: spaceAID)
        await engine.persistSessionNow()
        containerView?.detachIfCurrentlyHosting()
        await engine.shutdownAndCloseStorage()
        try await db.closeStorage()

        let relaunchedDB = try makeTrackedDatabase(at: dbURL)
        let relaunchedBlocker = makeTrackedBlockerStore(at: blockerDir)
        let relaunchedEngine = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: spaceAID,
            storage: relaunchedDB,
            contentBlocker: relaunchedBlocker
        )
        await relaunchedEngine.bootstrapStorageAndRestoreSession()

        let warmSummary = try XCTUnwrap(relaunchedBlocker.activeRuleSummary)
        XCTAssertTrue(warmSummary.compiledFromCache, "Relaunch against existing store dir must load from compiled cache")
        XCTAssertEqual(warmSummary.ruleCount, 128)
        XCTAssertFalse(warmSummary.usingFallback)

        XCTAssertTrue(relaunchedEngine.isProtectionPaused(for: "127.0.0.1", in: .space(spaceAID)))
        XCTAssertFalse(relaunchedEngine.isProtectionPaused(for: "127.0.0.1", in: .space(spaceBID)))

        // Confirm Space A remains unblocked after relaunch.
        attachActiveWebView(from: relaunchedEngine)
        try await waitForBlockingPageLoad(on: relaunchedEngine)
        let relaunchedAView = try XCTUnwrap(relaunchedEngine.activeWebView)
        let relaunchedALoadID = try await evaluateString("document.getElementById('load-id').textContent", in: relaunchedAView)
        try await fixtures.originA.resetStats()
        relaunchedEngine.reload()
        try await waitForBlockingPageLoad(on: relaunchedEngine, previousLoadID: relaunchedALoadID)
        let statsRelaunchedA = try await fixtures.originA.fetchStats()
        XCTAssertGreaterThanOrEqual(
            statsRelaunchedA.requestCount(forPath: "/blocked-tracker/pixel.png"),
            1,
            "Space A persisted site exception must survive relaunch"
        )

        // Confirm Space B remains protected after relaunch.
        try await fixtures.originA.resetStats()
        relaunchedEngine.selectSpace(id: spaceBID)
        attachActiveWebView(from: relaunchedEngine)
        try await waitForBlockingPageLoad(on: relaunchedEngine)
        let statsRelaunchedB = try await fixtures.originA.fetchStats()
        XCTAssertEqual(
            statsRelaunchedB.requestCount(forPath: "/blocked-tracker/pixel.png"),
            0,
            "Space B must remain protected after relaunch"
        )
    }

    // MARK: - Test 3: First-Request Protection After Cold Launch & Session Restore

    func testFirstRequestProtectionAfterLaunchAndSessionRestore() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p4-first-request-restore")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let freshBlockerDir = tempRoot.appendingPathComponent("FreshContentRuleLists", isDirectory: true)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        let blockingURL = fixtures.originA.url(for: "/phase4/blocking-page")

        // 1. Seed a persisted session whose active tab is originA /phase4/blocking-page, then shut down cleanly.
        do {
            let seedDB = try makeTrackedDatabase(at: dbURL)
            let seedEngine = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: seedDB)
            seedEngine.navigate(input: blockingURL.absoluteString)
            attachActiveWebView(from: seedEngine)
            try await waitForBlockingPageLoad(on: seedEngine)
            await seedEngine.persistSessionNow()
            containerView?.detachIfCurrentlyHosting()
            await seedEngine.shutdownAndCloseStorage()
            try await seedDB.closeStorage()
        }

        // 2. Reset all server counters so every request below is strictly from cold launch + session restore.
        try await fixtures.resetAll()

        let relaunchedDB = try makeTrackedDatabase(at: dbURL)
        let freshBlocker = makeTrackedBlockerStore(at: freshBlockerDir)
        let relaunchedEngine = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: engID,
            storage: relaunchedDB,
            contentBlocker: freshBlocker
        )

        await relaunchedEngine.prepareContentBlockerIfNeeded()
        await relaunchedEngine.bootstrapStorageAndRestoreSession()
        attachActiveWebView(from: relaunchedEngine)
        try await waitForBlockingPageLoad(on: relaunchedEngine)

        let coldSummary = try XCTUnwrap(freshBlocker.activeRuleSummary)
        XCTAssertFalse(coldSummary.compiledFromCache, "Fresh store directory must cold-compile rules before restore")
        XCTAssertEqual(coldSummary.ruleCount, 128)
        XCTAssertFalse(coldSummary.usingFallback)

        let stats = try await fixtures.originA.fetchStats()
        XCTAssertEqual(stats.requestCount(forPath: "/phase4/blocking-page"), 1)
        XCTAssertGreaterThanOrEqual(stats.requestCount(forPath: "/allowed/image.png"), 1)
        XCTAssertEqual(
            stats.requestCount(forPath: "/blocked-tracker/pixel.png"),
            0,
            "VERY FIRST restored request after launch must block tracker pixel before network traffic"
        )
        XCTAssertEqual(
            stats.requestCount(forPath: "/ads/blocked-banner.js"),
            0,
            "VERY FIRST restored request after launch must block ad script before network traffic"
        )

        let webView = try XCTUnwrap(relaunchedEngine.activeWebView)
        let bannerType = try await evaluateString("typeof window.__sequoiaBlockedBannerLoaded", in: webView)
        XCTAssertEqual(bannerType, "undefined")
        let adDisplay = try await evaluateString(
            "getComputedStyle(document.getElementById('cosmetic-ad')).display",
            in: webView
        )
        XCTAssertEqual(adDisplay, "none")
    }

    // MARK: - Test 4: Redirect Rule Re-Evaluation & Google Auth Compatibility (Shields ON vs OFF)

    func testRedirectReevaluatesSiteExceptionsAndGoogleAuthFlowsSucceedWithProtectionOnAndOff() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p4-redirect-and-auth")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let blockerDir = tempRoot.appendingPathComponent("ContentRuleLists", isDirectory: true)

        let db = try makeTrackedDatabase(at: dbURL)
        let blocker = makeTrackedBlockerStore(at: blockerDir)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let engine = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: spaceID,
            storage: db,
            contentBlocker: blocker
        )
        await engine.prepareContentBlockerIfNeeded()
        await engine.persistSessionNow()

        let portA = try XCTUnwrap(fixtures.originA.baseURL.port)
        let targetOriginBBlocking = fixtures.originB.url(for: "/phase4/blocking-page")
        let encodedTarget = targetOriginBBlocking.absoluteString
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
            ?? targetOriginBBlocking.absoluteString
        let redirectURL = try XCTUnwrap(
            URL(string: "http://localhost:\(portA)/phase4/redirect-to-other?target=\(encodedTarget)")
        )

        // 1A. Redirect from paused host ("localhost") -> protected host ("127.0.0.1") re-attaches rules on 302.
        engine.setSiteProtectionPaused(true, for: "localhost", in: .space(spaceID))
        XCTAssertTrue(engine.isProtectionPaused(for: "localhost", in: .space(spaceID)))
        XCTAssertFalse(engine.isProtectionPaused(for: "127.0.0.1", in: .space(spaceID)))

        try await fixtures.resetAll()
        engine.navigate(input: redirectURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForBlockingPageLoad(on: engine)

        XCTAssertEqual(engine.activeTab.url?.host, "127.0.0.1")
        XCTAssertEqual(engine.activeTab.url?.port, fixtures.originB.baseURL.port)
        XCTAssertFalse(engine.activeTabShieldState().isSitePaused)
        XCTAssertTrue(engine.activeTabShieldState().isApplyingToCurrentTab)

        let statsOriginBProtected = try await fixtures.originB.fetchStats()
        XCTAssertGreaterThanOrEqual(statsOriginBProtected.requestCount(forPath: "/allowed/image.png"), 1)
        XCTAssertEqual(
            statsOriginBProtected.requestCount(forPath: "/blocked-tracker/pixel.png"),
            0,
            "Redirect from paused host to protected host must re-evaluate and block trackers"
        )
        XCTAssertEqual(statsOriginBProtected.requestCount(forPath: "/ads/blocked-banner.js"), 0)

        let redirectedView = try XCTUnwrap(engine.activeWebView)
        let adDisplayAfterRedirect = try await evaluateString(
            "getComputedStyle(document.getElementById('cosmetic-ad')).display",
            in: redirectedView
        )
        XCTAssertEqual(adDisplayAfterRedirect, "none")

        // 1B. Reverse redirect: protected host ("localhost") -> paused host ("127.0.0.1") detaches rules on 302.
        // Open a clean Start Page tab before changing exceptions so no prior tab triggers an unrelated reload.
        let reverseTab = engine.openNewTab(in: .space(spaceID), url: nil, activate: true)
        engine.setSiteProtectionPaused(false, for: "localhost", in: .space(spaceID))
        engine.setSiteProtectionPaused(true, for: "127.0.0.1", in: .space(spaceID))

        try await fixtures.resetAll()
        engine.navigate(input: redirectURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForBlockingPageLoad(on: engine)

        let reverseRedirectView = try XCTUnwrap(engine.activeWebView)
        let statsOriginBPaused = try await fixtures.originB.fetchStats()
        XCTAssertGreaterThanOrEqual(
            statsOriginBPaused.requestCount(forPath: "/blocked-tracker/pixel.png"),
            1,
            "Redirect from protected host to paused host must detach rules"
        )
        let adDisplayPausedRedirect = try await evaluateString(
            "getComputedStyle(document.getElementById('cosmetic-ad')).display",
            in: reverseRedirectView
        )
        XCTAssertNotEqual(adDisplayPausedRedirect, "none")

        // Close reverse tab and clear all exceptions so Shields are fully ON for Google Auth compatibility checks.
        engine.closeTab(id: reverseTab.id)
        let cleanStartTab = engine.openNewTab(in: .space(spaceID), url: nil, activate: true)
        engine.setSiteProtectionPaused(false, for: "127.0.0.1", in: .space(spaceID))
        await engine.flushPendingPersistenceWrites()
        _ = cleanStartTab

        // 2. /auth/prompt-vs-button with Shields ON: blocks unsolicited prompt script, allows intentional sign-in.
        try await fixtures.originA.resetStats()
        let promptURL = fixtures.originA.url(for: "/auth/prompt-vs-button")
        engine.navigate(input: promptURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/prompt-vs-button")

        let promptView = try XCTUnwrap(engine.activeWebView)
        let unsolicitedType = try await evaluateString("typeof window.__unsolicitedPromptLoaded", in: promptView)
        XCTAssertEqual(unsolicitedType, "undefined", "Unsolicited auth prompt script must be blocked")

        _ = try await promptView.evaluateJavaScript("document.getElementById('signin-btn').click(); true")
        try await waitUntilAsync(timeout: 5.0, description: "intentional sign-in fetch completes") {
            try await self.evaluateBool("window.__intentionalLoginDone === true", in: promptView)
        }

        let promptStats = try await fixtures.originA.fetchStats()
        XCTAssertEqual(
            promptStats.requestCount(forPath: "/tracker/unsolicited-auth-prompt.js"),
            0,
            "Unsolicited prompt script must have zero network requests with Shields ON"
        )
        XCTAssertEqual(
            promptStats.requestCount(forPath: "/auth/intentional-login"),
            1,
            "Intentional Sign-In button request must succeed with Shields ON"
        )

        // 3. Complete loopback OAuth popup + full-page cookie flow succeeds identically with Shields ON and OFF.
        try await runOAuthPopupAndFullPageFlow(engine: engine, token: "p4shieldson")

        engine.setContentBlockerEnabled(false)
        XCTAssertEqual(engine.contentBlockerStatus, .disabled)
        try await runOAuthPopupAndFullPageFlow(engine: engine, token: "p4shieldsoff")

        engine.setContentBlockerEnabled(true)
        await engine.prepareContentBlockerIfNeeded()
        XCTAssertTrue(engine.contentBlockerStatus.isActive)
    }

    // MARK: - Test 5: Complete Spaces CRUD, Persistence, Safe Deletion & Isolation Across Relaunch

    func testCompleteSpacesCRUDPersistenceSafeDeletionAndIsolationAcrossRelaunch() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p4-spaces-crud-delete")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let blockerDir = tempRoot.appendingPathComponent("ContentRuleLists", isDirectory: true)

        let db = try makeTrackedDatabase(at: dbURL)
        let blocker = makeTrackedBlockerStore(at: blockerDir)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id

        let engine = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: engID,
            storage: db,
            contentBlocker: blocker
        )
        await engine.prepareContentBlockerIfNeeded()
        await engine.persistSessionNow()

        let pageAURL = fixtures.originA.url(for: "/page-a")
        let pageBURL = fixtures.originA.url(for: "/page-b")
        let storageURL = fixtures.originA.url(for: "/storage")

        // 1. Populate Engineering with normal tabs and a shared cross-Space GlobalPin.
        engine.navigate(input: pageAURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")

        let sharedTab = engine.openNewTab(in: .space(engID), url: pageBURL, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-b")
        engine.sharePinAcrossSpaces(tabID: sharedTab.id)
        let sharedPinID = try XCTUnwrap(engine.globalPins.first?.id, "Shared cross-Space pin should exist")
        await engine.persistSessionNow()

        // 2. Create new Space ("Research", cyan preset) and populate tabs, cookies/localStorage,
        //    bookmark, history, download record, and site exception inside it.
        let cyanPreset = try XCTUnwrap(SpaceColorPreset.allPresets.first(where: { $0.id == "cyan" }))
        let researchSpace = try XCTUnwrap(
            engine.createSpace(name: "Research", colorPreset: cyanPreset, activate: true)
        )
        let researchID = researchSpace.id
        disposableSpaceIDs.append(researchID)
        await engine.flushPendingPersistenceWrites()

        XCTAssertEqual(engine.activeSpaceID, researchID)
        XCTAssertEqual(researchSpace.name, "Research")
        XCTAssertEqual(researchSpace.dotColorHexDark, cyanPreset.darkHex)

        engine.navigate(input: storageURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")

        let researchView = try XCTUnwrap(engine.activeWebView)
        let storageWrite = try await callStorageFunction("writeAll", argument: "research-cookie-val", in: researchView)
        XCTAssertEqual(storageWrite["cookie"] as? String, "research-cookie-val")
        XCTAssertEqual(storageWrite["localStorage"] as? String, "research-cookie-val")

        engine.toggleBookmarkForCurrentTab()
        let loadIDBeforePause = try await evaluateString("document.getElementById('load-id').textContent", in: researchView)
        engine.toggleSiteProtectionForActiveTab()
        try await waitUntilAsync(timeout: 15.0, description: "Research /storage finishes reload after site pause") {
            guard !engine.activeTab.isLoading, !researchView.isLoading else { return false }
            let currentID = (try? await researchView.evaluateJavaScript("document.getElementById('load-id').textContent") as? String) ?? ""
            return !currentID.isEmpty && currentID != loadIDBeforePause
        }

        try await db.upsertDownload(
            DownloadRecord(
                spaceID: researchID,
                isPrivate: false,
                filename: "research-notes.pdf",
                state: .completed
            )
        )
        await engine.flushPendingPersistenceWrites()
        await engine.persistSessionNow()

        // 3. Rename "Research" -> "Deep Research" and verify persisted across relaunch.
        XCTAssertTrue(engine.renameSpace(id: researchID, newName: "Deep Research"))
        await engine.flushPendingPersistenceWrites()
        await engine.persistSessionNow()

        containerView?.detachIfCurrentlyHosting()
        await engine.shutdownAndCloseStorage()
        try await db.closeStorage()

        let db2 = try makeTrackedDatabase(at: dbURL)
        let blocker2 = makeTrackedBlockerStore(at: blockerDir)
        let engine2 = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: engID,
            storage: db2,
            contentBlocker: blocker2
        )
        await engine2.bootstrapStorageAndRestoreSession()

        XCTAssertTrue(
            engine2.spaces.contains(where: { $0.id == researchID && $0.name == "Deep Research" }),
            "Renamed Space 'Deep Research' must persist across relaunch"
        )
        XCTAssertEqual(engine2.activeSpaceID, researchID)
        attachActiveWebView(from: engine2)
        try await waitForNavigation(on: engine2, expectedPercentEncodedPath: "/storage")

        // 4. Fetch accurate deletion summary for "Deep Research".
        let optionalSummary = await engine2.deletionSummary(forSpace: researchID)
        let summary = try XCTUnwrap(optionalSummary)
        XCTAssertEqual(summary.spaceID, researchID)
        XCTAssertEqual(summary.spaceName, "Deep Research")
        XCTAssertGreaterThanOrEqual(summary.openTabCount, 1)
        XCTAssertGreaterThanOrEqual(summary.bookmarkCount, 1)
        XCTAssertGreaterThanOrEqual(summary.historyCount, 1)
        XCTAssertGreaterThanOrEqual(summary.downloadCount, 1)
        XCTAssertGreaterThanOrEqual(summary.exceptionCount, 1)

        let researchTabIDsBeforeDelete = engine2.tabStore.tabs(inSpace: researchID).map(\.id)
        XCTAssertNotNil(engine2.registry.existingWebView(for: engine2.activeTabID))

        // 5. Confirm deletion -> verify clean teardown, fallback Space selection, zero SQLite/FTS orphans,
        //    and 100% preservation of Engineering tabs & shared cross-Space pins.
        let deletionResult = await engine2.deleteSpaceConfirmed(id: researchID)
        XCTAssertTrue(deletionResult.succeeded, "Space deletion must succeed: \(deletionResult.warningMessage ?? "")")
        XCTAssertNil(deletionResult.warningMessage)
        XCTAssertFalse(engine2.spaces.contains(where: { $0.id == researchID }))
        XCTAssertNotEqual(engine2.activeSpaceID, researchID, "Fallback active Space must be selected cleanly")

        for tabID in researchTabIDsBeforeDelete {
            XCTAssertNil(
                engine2.registry.existingWebView(for: tabID),
                "All live WebViews for deleted Space must be closed"
            )
        }

        let researchIDString = researchID.uuidString
        let residualCounts = try await db2.executeTestRead { database -> (Int, Int, Int, Int, Int, Int, Int) in
            let spaceRows = try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM spaces WHERE id = ?",
                arguments: [researchIDString]
            ) ?? 0
            let historyRows = try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM history_entries WHERE spaceId = ?",
                arguments: [researchIDString]
            ) ?? 0
            let bookmarkRows = try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM bookmarks WHERE spaceId = ?",
                arguments: [researchIDString]
            ) ?? 0
            let downloadRows = try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM downloads WHERE spaceId = ?",
                arguments: [researchIDString]
            ) ?? 0
            let exceptionRows = try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM site_exceptions WHERE spaceId = ?",
                arguments: [researchIDString]
            ) ?? 0
            let orphanHistoryFTS = try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM history_fts WHERE rowid NOT IN (SELECT id FROM history_entries)"
            ) ?? 0
            let orphanBookmarkFTS = try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM bookmark_fts WHERE rowid NOT IN (SELECT id FROM bookmarks)"
            ) ?? 0
            return (
                spaceRows,
                historyRows,
                bookmarkRows,
                downloadRows,
                exceptionRows,
                orphanHistoryFTS,
                orphanBookmarkFTS
            )
        }
        XCTAssertEqual(residualCounts.0, 0, "Deleted Space row must be removed")
        XCTAssertEqual(residualCounts.1, 0, "Deleted Space history rows must be removed")
        XCTAssertEqual(residualCounts.2, 0, "Deleted Space bookmark rows must be removed")
        XCTAssertEqual(residualCounts.3, 0, "Deleted Space download rows must be removed")
        XCTAssertEqual(residualCounts.4, 0, "Deleted Space site_exceptions rows must be removed")
        XCTAssertEqual(residualCounts.5, 0, "history_fts must contain ZERO orphan rows after Space deletion")
        XCTAssertEqual(residualCounts.6, 0, "bookmark_fts must contain ZERO orphan rows after Space deletion")

        XCTAssertTrue(
            engine2.globalPins.contains(where: { $0.id == sharedPinID }),
            "Shared cross-Space GlobalPin must remain intact after deleting another Space"
        )
        let engPathsAfterDelete = Set(engine2.tabStore.tabs(inSpace: engID).compactMap { $0.url?.path })
        XCTAssertTrue(engPathsAfterDelete.contains("/page-a"))
        XCTAssertTrue(engPathsAfterDelete.contains("/page-b"))

        // 6. Relaunch again and verify "Deep Research" remains permanently deleted while Engineering survives.
        containerView?.detachIfCurrentlyHosting()
        await engine2.shutdownAndCloseStorage()
        try await db2.closeStorage()

        let db3 = try makeTrackedDatabase(at: dbURL)
        let blocker3 = makeTrackedBlockerStore(at: blockerDir)
        let engine3 = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: engID,
            storage: db3,
            contentBlocker: blocker3
        )
        await engine3.bootstrapStorageAndRestoreSession()

        XCTAssertEqual(engine3.sessionRestoreStatus, .restored)
        XCTAssertFalse(engine3.spaces.contains(where: { $0.id == researchID }))
        XCTAssertFalse(engine3.spaces.contains(where: { $0.name == "Deep Research" }))
        XCTAssertTrue(engine3.globalPins.contains(where: { $0.id == sharedPinID }))
        let engPathsAfterRelaunch = Set(engine3.tabStore.tabs(inSpace: engID).compactMap { $0.url?.path })
        XCTAssertTrue(engPathsAfterRelaunch.contains("/page-a"))
        XCTAssertTrue(engPathsAfterRelaunch.contains("/page-b"))
    }

    // MARK: - Helpers

    private func runOAuthPopupAndFullPageFlow(engine: BrowserEngine, token: String) async throws {
        let originBEncoded = fixtures.originB.baseURL.absoluteString
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
            ?? fixtures.originB.baseURL.absoluteString

        // A. Cross-origin OAuth popup flow (/auth/opener -> Origin B login/consent/complete -> postMessage + autoclose).
        let openerURL = fixtures.originA.url(for: "/auth/opener?idpOrigin=\(originBEncoded)&autoclose=1")
        let openerTab = engine.openNewTab(in: .space(engine.activeSpaceID), url: openerURL, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/opener")

        let openerView = try XCTUnwrap(engine.activeWebView)
        openerView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

        let existingIDs = Set(engine.tabs.map(\.id))
        _ = try await openerView.evaluateJavaScript(
            "Boolean(window.openRedirectChainAuthPopup('autoclose=1&token=\(token)'))"
        )
        try await waitUntil(timeout: 10.0, description: "OAuth popup created for token \(token)") {
            engine.tabs.contains(where: { !existingIDs.contains($0.id) })
        }
        let popupTab = try XCTUnwrap(engine.tabs.first(where: { !existingIDs.contains($0.id) }))
        XCTAssertEqual(popupTab.openerTabID, openerTab.id)
        attachActiveWebView(from: engine)

        try await waitUntil(timeout: 10.0, description: "OAuth popup finishes and auto-closes for token \(token)") {
            !engine.tabs.contains(where: { $0.id == popupTab.id })
        }
        XCTAssertEqual(engine.activeTabID, openerTab.id)
        let popupStatus = try await evaluateString("document.getElementById('auth-status').textContent", in: openerView)
        let popupResult = try await evaluateString("document.getElementById('auth-result').textContent", in: openerView)
        XCTAssertEqual(popupStatus, "ok")
        XCTAssertTrue(popupResult.contains("synthetic-tester"))
        engine.closeTab(id: openerTab.id)

        // B. Full-page cross-origin OAuth redirect -> POST login -> 303 PRG -> /dashboard session cookie.
        let fullPageStart = fixtures.originA.url(
            for: "/auth/fullpage-start?idpOrigin=\(originBEncoded)&token=\(token)"
        )
        let authTab = engine.openNewTab(in: .space(engine.activeSpaceID), url: fullPageStart, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/idp/login")
        let idpView = try XCTUnwrap(engine.activeWebView)
        _ = try await idpView.evaluateJavaScript("document.getElementById('idp-login-form').submit(); true")
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/dashboard")

        let dashStatus = try await evaluateString("document.getElementById('session-status').textContent", in: idpView)
        XCTAssertEqual(dashStatus, "AUTH=YES:SYNTHETIC_OK_\(token)")

        // Log out cleanly so subsequent runs verify fresh cookie issuance.
        engine.navigate(input: fixtures.originA.url(for: "/auth/logout").absoluteString)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/session-check")
        let logoutStatus = try await evaluateString("document.getElementById('session-status').textContent", in: idpView)
        XCTAssertEqual(logoutStatus, "AUTH=NO")
        engine.closeTab(id: authTab.id)
    }

    private func makeTrackedDatabase(at url: URL) throws -> BrowserDatabase {
        let db = try BrowserDatabase(databaseURL: url)
        trackedDatabases.append(db)
        return db
    }

    private func makeTrackedBlockerStore(at url: URL) -> ContentBlockerStore {
        let store = ContentBlockerStore(storeDirectoryURL: url, bundle: .main)
        trackedContentBlockers.append(store)
        return store
    }

    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SequoiaPhase4Tests", isDirectory: true)
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        temporaryDirectories.append(dir)
        return dir
    }

    private func makeDisposableEngine(
        spaces: [BrowserSpace],
        activeSpaceID: UUID,
        storage: BrowserStorageManaging = NoOpBrowserStorage(),
        contentBlocker: ContentBlockingManaging = NoOpContentBlocker(status: .disabled),
        settings: BrowserSettings = .default
    ) -> BrowserEngine {
        XCTAssertTrue(
            BrowserSpace.productionSeedIDs.isDisjoint(with: Set(spaces.map(\.id))),
            "Phase 4 tests must exclusively use disposable Space UUIDs"
        )
        for space in spaces where !disposableSpaceIDs.contains(space.id) {
            disposableSpaceIDs.append(space.id)
        }
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let tabStore = TabStore(spaces: spaces, activeSpaceID: activeSpaceID)
        let engine = BrowserEngine(
            runtime: runtime,
            tabStore: tabStore,
            registry: WebViewRegistry(runtime: runtime),
            urlResolver: URLResolver(),
            commandSearch: CommandSearchEngine(),
            storage: storage,
            contentBlocker: contentBlocker,
            settings: settings
        )
        activeEngines.append(engine)
        return engine
    }

    private func attachActiveWebView(from engine: BrowserEngine) {
        containerView?.attach(engine.activeWebView)
        containerView?.layoutSubtreeIfNeeded()
    }

    private func waitForBlockingPageLoad(
        on engine: BrowserEngine,
        previousLoadID: String? = nil,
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
               components.percentEncodedPath == "/phase4/blocking-page"
            {
                let rawReady = try? await webView.evaluateJavaScript("window.__blockingPageReady === true")
                let ready = (rawReady as? Bool) ?? (rawReady as? NSNumber)?.boolValue ?? false
                if ready {
                    if let previousLoadID {
                        let currentID = (try? await webView.evaluateJavaScript(
                            "document.getElementById('load-id')?.textContent || ''"
                        ) as? String) ?? ""
                        if !currentID.isEmpty && currentID != previousLoadID {
                            return
                        }
                    } else {
                        return
                    }
                }
            }

            try await Task.sleep(for: .milliseconds(25))
        }

        XCTFail(
            "Timed out waiting for /phase4/blocking-page load "
                + "(tabURL=\(engine.activeTab.url?.absoluteString ?? "nil"), isLoading=\(engine.activeTab.isLoading))"
        )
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
