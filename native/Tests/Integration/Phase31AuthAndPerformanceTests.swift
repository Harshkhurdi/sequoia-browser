import AppKit
import Foundation
import GRDB
import Observation
import QuartzCore
import SwiftUI
import WebKit
import XCTest
@testable import SequoiaBrowser

@MainActor
private final class DisplayLinkFrameWaiter: NSObject {
    private var didFire = false
    private var activeLink: CADisplayLink?

    func waitForNextFrame(on window: NSWindow, timeoutSeconds: TimeInterval = 0.1) -> Bool {
        didFire = false
        let link = window.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        activeLink = link
        link.add(to: .main, forMode: .default)
        link.add(to: .main, forMode: .common)

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !didFire && Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: deadline)
        }

        link.invalidate()
        activeLink = nil
        return didFire
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        didFire = true
        link.invalidate()
        activeLink = nil
    }
}

@MainActor
@Observable
private final class Phase31ShellHostState {
    var isCommandPalettePresented: Bool = false
    var commandPaletteOpensInNewTab: Bool = false
    var isSettingsPresented: Bool = false
    var addressFocusRequestID: UUID = UUID()
}

@MainActor
private struct Phase31ShellTestHostView: View {
    let engine: BrowserEngine
    @Bindable var hostState: Phase31ShellHostState

    var body: some View {
        BrowserShellView(
            engine: engine,
            isCommandPalettePresented: $hostState.isCommandPalettePresented,
            commandPaletteOpensInNewTab: $hostState.commandPaletteOpensInNewTab,
            isSettingsPresented: $hostState.isSettingsPresented,
            addressFocusRequestID: hostState.addressFocusRequestID
        )
    }
}

@MainActor
final class Phase31AuthAndPerformanceTests: XCTestCase {
    private var fixtures: FixtureEnvironment!
    private var testWindow: NSWindow?
    private var containerView: WebViewContainerView?
    private var shellHostingView: NSHostingView<Phase31ShellTestHostView>?
    private var shellHostState: Phase31ShellHostState?
    private var activeEngines: [BrowserEngine] = []
    private var trackedDatabases: [BrowserDatabase] = []
    private var trackedManagedStorages: [ManagedBrowserStorage] = []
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
        disposableSpaceIDs = []
        temporaryDirectories = []
        isolatedPrefStores = []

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

        // Step 2: Drain pending persistence, tear down WebViews, close engine storage,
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

        // Step 5: Release strong references and remove isolated preference files.
        enginesToTeardown.removeAll()
        managedToClose.removeAll()
        databasesToClose.removeAll()
        for prefs in isolatedPrefStores {
            prefs.removeIsolatedSuite()
        }
        isolatedPrefStores.removeAll()

        // Step 6: Drain RunLoop so ARC/SQLite vnodes release completely.
        await drainMainRunLoop(milliseconds: 50)

        // Step 7: Only after all SQLite pools are closed & released, delete temp directories.
        for dir in temporaryDirectories {
            try? FileManager.default.removeItem(at: dir)
        }
        temporaryDirectories.removeAll()

        fixtures?.tearDown()
        fixtures = nil
        try await super.tearDown()
    }

    // MARK: - A41: Browser Identification (Honest User-Agent Without Spoofing)

    func testA41BrowserUserAgentIncludesSequoiaWithoutSpoofing() async throws {
        let engine = makeDisposableEngine()
        engine.navigate(input: fixtures.originA.url(for: "/echo-ua").absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/echo-ua")

        let webView = try XCTUnwrap(engine.activeWebView)
        let receivedUA = try await evaluateString("document.getElementById('ua').textContent", in: webView)
        let jsUA = try await evaluateString("window.__receivedUA", in: webView)

        XCTAssertEqual(receivedUA, jsUA)
        XCTAssertTrue(
            receivedUA.contains("SequoiaBrowser/0.1.0"),
            "Expected SequoiaBrowser/0.1.0 in User-Agent, got: \(receivedUA)"
        )
        XCTAssertTrue(
            receivedUA.contains("AppleWebKit"),
            "Expected AppleWebKit in User-Agent, got: \(receivedUA)"
        )
        XCTAssertFalse(receivedUA.contains("Safari/"), "User-Agent must not spoof Safari/: \(receivedUA)")
        XCTAssertFalse(receivedUA.contains("Chrome/"), "User-Agent must not spoof Chrome/: \(receivedUA)")
        XCTAssertFalse(receivedUA.contains("Firefox/"), "User-Agent must not spoof Firefox/: \(receivedUA)")
    }

    // MARK: - A42: Complete 10-Scenario OAuth Popup Lifecycle

    func testA42OAuthPopupLifecycleScenarios() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p31-a42")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let db = try makeTrackedDatabase(at: dbURL)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: spaceID, storage: db)
        await engine.persistSessionNow()

        let originBEncoded = fixtures.originB.baseURL.absoluteString
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? fixtures.originB.baseURL.absoluteString
        let sameOriginOpenerURL = fixtures.originA.url(for: "/auth/opener")
        let crossOriginOpenerURL = fixtures.originA.url(for: "/auth/opener?idpOrigin=\(originBEncoded)")
        let crossOriginAutoCloseOpenerURL = fixtures.originA.url(
            for: "/auth/opener?idpOrigin=\(originBEncoded)&autoclose=1"
        )

        // Scenario 1: Direct popup URL (/auth/idp/direct).
        do {
            let (openerID, openerView) = try await openAuthOpenerTab(engine: engine, url: sameOriginOpenerURL)
            let popupID = try await triggerPopup(
                js: "window.openDirectAuthPopup('token=s1')",
                openerID: openerID,
                openerView: openerView,
                engine: engine
            )
            let popupTab = try XCTUnwrap(engine.tabStore.tab(withID: popupID))
            XCTAssertFalse(popupTab.isStartPage)
            XCTAssertEqual(popupTab.openerTabID, openerID)
            attachActiveWebView(from: engine)
            try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/idp/direct")
            let popupView = try XCTUnwrap(engine.activeWebView)
            let hasOpener = try await evaluateString("document.getElementById('has-opener').textContent", in: popupView)
            XCTAssertEqual(hasOpener, "true")
            engine.closeTab(id: popupID)
            engine.closeTab(id: openerID)
        }

        // Scenario 2: Initially blank popup followed immediately by navigation.
        do {
            let (openerID, openerView) = try await openAuthOpenerTab(engine: engine, url: sameOriginOpenerURL)
            let popupID = try await triggerPopup(
                js: "window.openBlankImmediateAuthPopup('token=s2')",
                openerID: openerID,
                openerView: openerView,
                engine: engine
            )
            let popupTab = try XCTUnwrap(engine.tabStore.tab(withID: popupID))
            XCTAssertFalse(popupTab.isStartPage, "Blank popup must NEVER render Start Page")
            XCTAssertNotNil(engine.registry.existingWebView(for: popupID))
            attachActiveWebView(from: engine)
            try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/idp/login")
            let popupView = try XCTUnwrap(engine.activeWebView)
            let hasOpener = try await evaluateString("document.getElementById('has-opener').textContent", in: popupView)
            XCTAssertEqual(hasOpener, "true")
            engine.closeTab(id: popupID)
            engine.closeTab(id: openerID)
        }

        // Scenario 3: Delayed blank popup navigation (120ms timer).
        do {
            let (openerID, openerView) = try await openAuthOpenerTab(engine: engine, url: sameOriginOpenerURL)
            let popupID = try await triggerPopup(
                js: "window.openBlankDelayedAuthPopup(120, 'token=s3')",
                openerID: openerID,
                openerView: openerView,
                engine: engine
            )
            let initialPopupTab = try XCTUnwrap(engine.tabStore.tab(withID: popupID))
            XCTAssertFalse(initialPopupTab.isStartPage, "Delayed blank popup must stay out of Start Page")
            XCTAssertNotNil(engine.registry.existingWebView(for: popupID))
            attachActiveWebView(from: engine)
            try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/idp/login")
            engine.closeTab(id: popupID)
            engine.closeTab(id: openerID)
        }

        // Scenario 4: Multi-hop redirect chain inside popup (login?chain=1 -> consent -> complete).
        do {
            let (openerID, openerView) = try await openAuthOpenerTab(engine: engine, url: sameOriginOpenerURL)
            let popupID = try await triggerPopup(
                js: "window.openRedirectChainAuthPopup('autoclose=0&token=chain4')",
                openerID: openerID,
                openerView: openerView,
                engine: engine
            )
            attachActiveWebView(from: engine)
            try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/idp/complete")
            let popupView = try XCTUnwrap(engine.activeWebView)
            let posted = try await evaluateString("document.getElementById('posted-message').textContent", in: popupView)
            XCTAssertEqual(posted, "true")
            engine.closeTab(id: popupID)
            engine.closeTab(id: openerID)
        }

        // Scenarios 5 & 6: Cross-origin popup transition (Origin A -> Origin B) + window.opener.postMessage delivery.
        do {
            let (openerID, openerView) = try await openAuthOpenerTab(engine: engine, url: crossOriginOpenerURL)
            let popupID = try await triggerPopup(
                js: "window.openRedirectChainAuthPopup('autoclose=0&token=xorigin56')",
                openerID: openerID,
                openerView: openerView,
                engine: engine
            )
            attachActiveWebView(from: engine)
            try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/idp/complete")
            XCTAssertEqual(engine.activeTab.url?.port, fixtures.originB.baseURL.port)

            try await waitUntilAsync(timeout: 5.0, description: "cross-origin postMessage delivered to Origin A opener") {
                let status = (try? await openerView.evaluateJavaScript("document.getElementById('auth-status').textContent") as? String) ?? ""
                return status == "ok"
            }
            let authResult = try await evaluateString("document.getElementById('auth-result').textContent", in: openerView)
            let msgOrigin = try await evaluateString("window.__oauthMessageOrigin", in: openerView)
            XCTAssertTrue(authResult.contains("synthetic-tester"))
            XCTAssertEqual(msgOrigin, fixtures.originB.baseURL.absoluteString)

            engine.closeTab(id: popupID)
            engine.closeTab(id: openerID)
        }

        // Scenario 7: User cancellation flow (/auth/idp/cancel -> cancelled postMessage + clean close).
        do {
            let (openerID, openerView) = try await openAuthOpenerTab(engine: engine, url: crossOriginOpenerURL)
            let popupID = try await triggerPopup(
                js: "window.openCancelAuthPopup()",
                openerID: openerID,
                openerView: openerView,
                engine: engine
            )
            attachActiveWebView(from: engine)

            try await waitUntil(timeout: 10.0, description: "cancelled popup closes cleanly") {
                !engine.tabs.contains(where: { $0.id == popupID })
            }
            XCTAssertNil(engine.registry.existingWebView(for: popupID))
            XCTAssertEqual(engine.activeTabID, openerID)

            let cancelStatus = try await evaluateString("document.getElementById('auth-status').textContent", in: openerView)
            let cancelPayload = try await evaluateString("document.getElementById('auth-result').textContent", in: openerView)
            XCTAssertEqual(cancelStatus, "cancelled")
            XCTAssertTrue(cancelPayload.contains("access_denied"))
            engine.closeTab(id: openerID)
        }

        // Scenario 8: Script-requested window.close() (?autoclose=1) removes WebView & returns focus to openerTabID.
        do {
            let (openerID, openerView) = try await openAuthOpenerTab(engine: engine, url: crossOriginAutoCloseOpenerURL)
            let popupID = try await triggerPopup(
                js: "window.openRedirectChainAuthPopup('autoclose=1&token=auto8')",
                openerID: openerID,
                openerView: openerView,
                engine: engine
            )
            attachActiveWebView(from: engine)

            try await waitUntil(timeout: 10.0, description: "autoclose popup tab closes and returns to opener") {
                !engine.tabs.contains(where: { $0.id == popupID })
            }
            XCTAssertNil(engine.registry.existingWebView(for: popupID))
            XCTAssertEqual(engine.activeTabID, openerID, "Closing popup must return active focus to openerTabID")
            let status = try await evaluateString("document.getElementById('auth-status').textContent", in: openerView)
            XCTAssertEqual(status, "ok")
            engine.closeTab(id: openerID)
        }

        // Scenario 9: Opener closed while popup is open -> no crash, popup stays operable and closes cleanly.
        do {
            let (openerID, openerView) = try await openAuthOpenerTab(engine: engine, url: sameOriginOpenerURL)
            let popupID = try await triggerPopup(
                js: "window.openDirectAuthPopup('token=s9')",
                openerID: openerID,
                openerView: openerView,
                engine: engine
            )
            attachActiveWebView(from: engine)
            try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/idp/direct")

            engine.closeTab(id: openerID)
            XCTAssertFalse(engine.tabs.contains(where: { $0.id == openerID }))
            XCTAssertTrue(engine.tabs.contains(where: { $0.id == popupID }))
            XCTAssertEqual(engine.activeTabID, popupID)

            engine.navigate(input: fixtures.originA.url(for: "/auth/idp/complete?autoclose=0&token=s9done").absoluteString)
            try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/idp/complete")
            engine.closeTab(id: popupID)
            XCTAssertNil(engine.registry.existingWebView(for: popupID))
        }

        // Scenario 10: Private browsing OAuth popup inherits .privateSession, delivers postMessage, zero SQLite leakage.
        do {
            let privOpener = engine.openNewPrivateTab(url: crossOriginAutoCloseOpenerURL)
            attachActiveWebView(from: engine)
            try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/opener")
            let privOpenerView = try XCTUnwrap(engine.activeWebView)
            privOpenerView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

            let existingIDs = Set(engine.tabs.map(\.id))
            _ = try await privOpenerView.evaluateJavaScript("window.openRedirectChainAuthPopup('autoclose=1&token=priv10canary')")
            try await waitUntil(timeout: 10.0, description: "private OAuth popup created") {
                engine.tabs.contains(where: { !existingIDs.contains($0.id) })
            }
            let privPopup = try XCTUnwrap(engine.tabs.first(where: { !existingIDs.contains($0.id) }))
            XCTAssertEqual(privPopup.identity, privOpener.identity, "Private popup must inherit opener .privateSession")
            XCTAssertTrue(privPopup.isPrivate)
            attachActiveWebView(from: engine)

            try await waitUntil(timeout: 10.0, description: "private autoclose popup finishes and closes") {
                !engine.tabs.contains(where: { $0.id == privPopup.id })
            }
            XCTAssertEqual(engine.activeTabID, privOpener.id)
            let privStatus = try await evaluateString("document.getElementById('auth-status').textContent", in: privOpenerView)
            XCTAssertEqual(privStatus, "ok")

            engine.closeActivePrivateSession()
            await drainMainRunLoop(milliseconds: 200)
            await engine.persistSessionNow()

            let dbHistory = try await db.listRecentHistory(spaceID: spaceID, limit: 100)
            XCTAssertFalse(dbHistory.contains(where: { $0.url.contains("priv10canary") }))
            let rawDB = try Data(contentsOf: dbURL)
            XCTAssertNil(rawDB.range(of: Data("priv10canary".utf8)))
        }
    }

    // MARK: - A43 & A44: Multi-Origin Cookie Persistence, Relaunch & Redirect/POST Safety

    func testA43A44AuthCookiePersistenceRedirectsAndNoPostReplay() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p31-a43-a44")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let db = try makeTrackedDatabase(at: dbURL)

        let testRuntime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let prefs = PreferencesStore(runtime: testRuntime)
        isolatedPrefStores.append(prefs)
        prefs.saveSettings(.default)

        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        let designID = spaces[1].id

        try await fixtures.resetAll()

        let (engine, host, window) = makeHostedShell(
            spaces: spaces,
            activeSpaceID: engID,
            storage: db
        )
        engine.onSettingsChanged = { prefs.saveSettings($0) }
        await engine.persistSessionNow()

        // 1. Full-page cross-origin OAuth redirect -> POST login -> 303 PRG -> /dashboard.
        let originBEncoded = fixtures.originB.baseURL.absoluteString
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? fixtures.originB.baseURL.absoluteString
        let startURL = fixtures.originA.url(for: "/auth/fullpage-start?idpOrigin=\(originBEncoded)&token=persist43")

        engine.navigate(input: startURL.absoluteString)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/idp/login")
        XCTAssertEqual(engine.activeTab.url?.port, fixtures.originB.baseURL.port)

        let idpWebView = try XCTUnwrap(engine.activeWebView)
        _ = try await idpWebView.evaluateJavaScript("document.getElementById('idp-login-form').submit()")
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/dashboard")
        XCTAssertEqual(engine.activeTab.url?.port, fixtures.originA.baseURL.port)

        let statsAfterSubmit = try await fixtures.originB.fetchStats()
        XCTAssertEqual(statsAfterSubmit.postSubmissions, 1)

        let dashStatus = try await evaluateString("document.getElementById('session-status').textContent", in: idpWebView)
        XCTAssertEqual(dashStatus, "AUTH=YES:SYNTHETIC_OK_persist43")

        // 2. Reload /dashboard -> ZERO POST replay (postSubmissions remains 1) and session cookie persists.
        let loadIDBeforeReload = try await evaluateString("document.getElementById('load-id').textContent", in: idpWebView)
        engine.reload()
        try await waitUntilAsync(timeout: 15.0, description: "/dashboard reload commits fresh load-id") {
            guard !engine.activeTab.isLoading, !idpWebView.isLoading else { return false }
            let currentLoadID = (try? await idpWebView.evaluateJavaScript("document.getElementById('load-id').textContent") as? String) ?? ""
            return !currentLoadID.isEmpty && currentLoadID != loadIDBeforeReload
        }
        let statsAfterReload = try await fixtures.originB.fetchStats()
        XCTAssertEqual(statsAfterReload.postSubmissions, 1, "Reload after PRG must never replay POST login")
        let statusAfterReload = try await evaluateString("document.getElementById('session-status').textContent", in: idpWebView)
        XCTAssertEqual(statusAfterReload, "AUTH=YES:SYNTHETIC_OK_persist43")

        // 3. Survives tab switch + full Side -> Compact -> Classic -> Side layout cycle.
        let dashTabID = engine.activeTabID
        let otherTab = engine.openNewTab(in: .space(engID), url: fixtures.originA.url(for: "/page-a"), activate: true)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")

        engine.selectTab(id: dashTabID)
        for arch: TabArchitecture in [.compactTop, .classicTop, .verticalSidebar] {
            engine.setTabArchitecture(arch)
            await pumpShellLayout(in: host, window: window)
        }

        // 4. Close the authenticated tab and open a brand-new tab in Engineering on /auth/session-check.
        engine.closeTab(id: dashTabID)
        engine.closeTab(id: otherTab.id)
        let sessionCheckURL = fixtures.originA.url(for: "/auth/session-check")
        engine.navigate(input: sessionCheckURL.absoluteString)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/session-check")
        let freshTabView = try XCTUnwrap(engine.activeWebView)
        let statusInFreshTab = try await evaluateString("document.getElementById('session-status').textContent", in: freshTabView)
        XCTAssertEqual(statusInFreshTab, "AUTH=YES:SYNTHETIC_OK_persist43")

        // 5. Design Space (separate disposable UUID) must see AUTH=NO.
        engine.selectSpace(id: designID)
        engine.navigate(input: sessionCheckURL.absoluteString)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/session-check")
        let designView = try XCTUnwrap(engine.activeWebView)
        let designStatus = try await evaluateString("document.getElementById('session-status').textContent", in: designView)
        XCTAssertEqual(designStatus, "AUTH=NO", "Different Space must have isolated auth cookies")

        // 6. Private session must see AUTH=NO; cookies set inside Private session disappear after close.
        _ = engine.openNewPrivateTab(url: sessionCheckURL)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/session-check")
        let privView = try XCTUnwrap(engine.activeWebView)
        let privInitial = try await evaluateString("document.getElementById('session-status').textContent", in: privView)
        XCTAssertEqual(privInitial, "AUTH=NO", "Private session must not see normal Space auth cookie")

        engine.navigate(input: fixtures.originA.url(for: "/auth/idp/complete?autoclose=0&token=privonly").absoluteString)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/idp/complete")
        engine.navigate(input: sessionCheckURL.absoluteString)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/session-check")
        let privAfterSet = try await evaluateString("document.getElementById('session-status').textContent", in: privView)
        XCTAssertEqual(privAfterSet, "AUTH=YES:SYNTHETIC_OK_privonly")

        engine.closeActivePrivateSession()
        await drainMainRunLoop(milliseconds: 200)

        _ = engine.openNewPrivateTab(url: sessionCheckURL)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/session-check")
        let freshPrivView = try XCTUnwrap(engine.activeWebView)
        let freshPrivStatus = try await evaluateString("document.getElementById('session-status').textContent", in: freshPrivView)
        XCTAssertEqual(freshPrivStatus, "AUTH=NO", "Fresh private session must not retain closed private cookies")
        engine.closeActivePrivateSession()
        await drainMainRunLoop(milliseconds: 100)

        // 7. Simulated relaunch: cleanly shut down engine + DB pool, instantiate brand-new ones with SAME Engineering UUID.
        window.contentView = nil
        window.close()
        self.testWindow = nil
        self.shellHostingView = nil
        self.shellHostState = nil
        await engine.persistSessionNow()
        await engine.shutdownAndCloseStorage()
        try? await db.closeStorage()
        await drainMainRunLoop(milliseconds: 100)

        let relaunchedDB = try makeTrackedDatabase(at: dbURL)
        let relaunched = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: relaunchedDB)
        let container = WebViewContainerView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768))
        let relaunchWindow = NSWindow(
            contentRect: NSRect(x: -2400, y: -2400, width: 1024, height: 768),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        relaunchWindow.isReleasedWhenClosed = false
        relaunchWindow.contentView = container
        relaunchWindow.orderBack(nil)
        self.containerView = container
        self.testWindow = relaunchWindow

        relaunched.navigate(input: sessionCheckURL.absoluteString)
        attachActiveWebView(from: relaunched)
        try await waitForNavigation(on: relaunched, expectedPercentEncodedPath: "/auth/session-check")
        let relaunchedView = try XCTUnwrap(relaunched.activeWebView)
        let relaunchedStatus = try await evaluateString("document.getElementById('session-status').textContent", in: relaunchedView)
        XCTAssertEqual(relaunchedStatus, "AUTH=YES:SYNTHETIC_OK_persist43", "Auth cookie must persist across simulated relaunch")

        // 8. Logout clears cookie -> AUTH=NO.
        let loadIDBeforeLogout = try await evaluateString("document.getElementById('load-id').textContent", in: relaunchedView)
        relaunched.navigate(input: fixtures.originA.url(for: "/auth/logout").absoluteString)
        try await waitUntilAsync(timeout: 15.0, description: "/auth/logout redirects to fresh /auth/session-check") {
            guard !relaunched.activeTab.isLoading,
                  !relaunchedView.isLoading,
                  relaunchedView.url?.path == "/auth/session-check"
            else {
                return false
            }
            let currentLoadID = (try? await relaunchedView.evaluateJavaScript("document.getElementById('load-id').textContent") as? String) ?? ""
            return !currentLoadID.isEmpty && currentLoadID != loadIDBeforeLogout
        }
        let statusAfterLogout = try await evaluateString("document.getElementById('session-status').textContent", in: relaunchedView)
        XCTAssertEqual(statusAfterLogout, "AUTH=NO", "Logout must clear session cookie")

        // 9. Raw SQLite DB & preferences.json must contain ZERO SYNTHETIC_OK_ cookie values.
        await relaunched.flushPendingPersistenceWrites()
        await relaunched.persistSessionNow()
        let filesToScan = [
            dbURL,
            URL(fileURLWithPath: dbURL.path + "-wal"),
            URL(fileURLWithPath: dbURL.path + "-shm"),
            prefs.fileURL,
        ].compactMap { $0 }
        for fileURL in filesToScan where FileManager.default.fileExists(atPath: fileURL.path) {
            let bytes = try Data(contentsOf: fileURL)
            XCTAssertNil(
                bytes.range(of: Data("SYNTHETIC_OK_".utf8)),
                "Auth session cookie value leaked into \(fileURL.lastPathComponent)"
            )
        }
    }

    // MARK: - A45: Synthetic Auth-Secret Callback Canaries Never Persist

    func testA45AuthSecretCallbackCanariesNeverPersist() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p31-a45")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let db = try makeTrackedDatabase(at: dbURL)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: spaceID, storage: db)
        await engine.persistSessionNow()

        let callbackURL = fixtures.originA.url(
            for: "/oauth/callback?code=CANARY_OAUTH_CODE_991&state=CANARY_STATE&sensitiveTitle=1#access_token=CANARY_JWT_882"
        )
        engine.navigate(input: callbackURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/oauth/callback")

        // Bookmarking & favoriting an auth-secret callback URL must be rejected.
        engine.toggleBookmarkForCurrentTab()
        XCTAssertEqual(engine.lastRejectionNotice, .authSecretNotPersistable)
        XCTAssertFalse(engine.isCurrentTabBookmarked)

        engine.lastRejectionNotice = nil
        engine.updateFavoriteSlot(
            spaceID: spaceID,
            slotIndex: 0,
            title: "OAuth Callback",
            url: callbackURL.absoluteString
        )
        XCTAssertEqual(engine.lastRejectionNotice, .authSecretNotPersistable)
        XCTAssertTrue(engine.activeSpaceFavorites[0].isEmpty)

        // Navigate onward to clean /dashboard and flush persistence.
        engine.navigate(input: fixtures.originA.url(for: "/dashboard").absoluteString)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/dashboard")
        await engine.flushPendingPersistenceWrites()
        await engine.persistSessionNow()

        let canaries = ["CANARY_OAUTH_CODE_991", "CANARY_JWT_882", "eyJhbGciOiJIUzI1NiJ9"]
        let history = try await db.listRecentHistory(spaceID: spaceID, limit: 100)
        let bookmarks = try await db.listBookmarks(spaceID: spaceID)
        let snapshot = try await db.loadSessionSnapshot()

        for canary in canaries {
            XCTAssertFalse(history.contains(where: { $0.url.contains(canary) || $0.title.contains(canary) }))
            XCTAssertFalse(bookmarks.contains(where: { $0.url.contains(canary) || $0.title.contains(canary) }))
            XCTAssertFalse(
                (snapshot?.savedTabs ?? []).contains(where: {
                    ($0.url ?? "").contains(canary) || $0.title.contains(canary)
                })
            )
            let ftsHist = try await db.searchHistory(spaceID: spaceID, query: canary, limit: 10)
            let ftsBm = try await db.searchBookmarks(spaceID: spaceID, query: canary, limit: 10)
            XCTAssertTrue(ftsHist.isEmpty)
            XCTAssertTrue(ftsBm.isEmpty)
        }

        let sqliteFiles = [
            dbURL,
            URL(fileURLWithPath: dbURL.path + "-wal"),
            URL(fileURLWithPath: dbURL.path + "-shm"),
        ]
        for fileURL in sqliteFiles where FileManager.default.fileExists(atPath: fileURL.path) {
            let raw = try Data(contentsOf: fileURL)
            for canary in canaries {
                XCTAssertNil(raw.range(of: Data(canary.utf8)), "Canary '\(canary)' leaked into \(fileURL.lastPathComponent)")
            }
        }

        // Ordinary public Google/web destinations remain eligible for persistence.
        XCTAssertTrue(PrivacyBoundary.isEligibleForPersistence(url: URL(string: "https://mail.google.com/mail/u/0/")))
        XCTAssertTrue(PrivacyBoundary.isEligibleForPersistence(url: URL(string: "https://drive.google.com/")))
    }

    // MARK: - A49: Phase 4 Prep Fixture Verification (Unsolicited Prompt vs Intentional Sign-In)

    func testA49UnsolicitedPromptVsIntentionalSignInFixture() async throws {
        let engine = makeDisposableEngine()
        let originBEncoded = fixtures.originB.baseURL.absoluteString
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? fixtures.originB.baseURL.absoluteString
        let url = fixtures.originA.url(for: "/auth/prompt-vs-button?idpOrigin=\(originBEncoded)")

        engine.navigate(input: url.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/prompt-vs-button")
        let webView = try XCTUnwrap(engine.activeWebView)

        let hasUnsolicited = try await evaluateBool(
            "document.querySelector('[data-unsolicited-signin-prompt=\"true\"]') !== null",
            in: webView
        )
        let hasIntentional = try await evaluateBool(
            "document.querySelector('[data-intentional-signin=\"true\"]') !== null",
            in: webView
        )
        XCTAssertTrue(hasUnsolicited)
        XCTAssertTrue(hasIntentional)

        _ = try await webView.evaluateJavaScript("document.getElementById('intentional-signin-btn').click()")
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/idp/login")
        XCTAssertEqual(engine.activeTab.url?.port, fixtures.originB.baseURL.port)
    }

    // MARK: - A33: 20-Cycle Presented-Frame Layout Settlement & Silent Media Continuity Benchmark

    func testA33TwentyCycleLayoutSettlementAndMediaContinuityBenchmark() async throws {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let (engine, host, window) = makeHostedShell(
            spaces: spaces,
            activeSpaceID: spaces[0].id,
            windowSize: NSSize(width: 1180, height: 760)
        )
        let tabID = engine.activeTabID

        try await fixtures.originA.resetStats()
        engine.navigate(input: fixtures.originA.url(for: "/media-continuity").absoluteString)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/media-continuity")
        await pumpShellLayout(in: host, window: window)

        let webView = try XCTUnwrap(engine.activeWebView)
        let initialIdentity = ObjectIdentifier(webView)
        let initialToken = try await evaluateString("window.__loadToken", in: webView)
        let initialTitle = engine.activeTab.title

        // Start silent HTML5 <audio> playback, fill #draft, and scroll to y = 600.
        let startedAny = try await webView.callAsyncJavaScript(
            "return await window.__startPlayback();",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        XCTAssertEqual(startedAny as? Bool, true, "Silent HTML5 audio playback should start cleanly")

        try await waitUntilAsync(timeout: 5.0, description: "HTML5 <audio> reaches playing state with currentTime > 0") {
            let playing = try await self.evaluateBool("window.__isPlaying()", in: webView)
            let time = try await self.evaluateDouble("window.__currentTime()", in: webView)
            return playing && time > 0
        }

        _ = try await webView.evaluateJavaScript(
            """
            (function () {
              document.getElementById('draft').value = 'sequoia-media-draft-33';
              window.scrollTo(0, 600);
              return true;
            })();
            """
        )
        await pumpShellLayout(in: host, window: window)
        try await waitUntilAsync(timeout: 5.0, description: "scrollY reaches >= 550") {
            let y = try await self.evaluateDouble("window.scrollY", in: webView)
            return y >= 550
        }

        let cycleTargets: [TabArchitecture] = [.compactTop, .classicTop, .verticalSidebar]

        // 1 warm-up cycle excluded from measurements.
        for target in cycleTargets {
            engine.setTabArchitecture(target)
            settlePresentedFrame(in: host, window: window)
        }

        // Measure 20 complete cycles (60 transitions) through layout + display + CATransaction + presentation tick.
        let clock = ContinuousClock()
        var samplesMs: [Double] = []
        samplesMs.reserveCapacity(60)

        for _ in 0..<20 {
            for target in cycleTargets {
                let start = clock.now
                engine.setTabArchitecture(target)
                settlePresentedFrame(in: host, window: window)
                samplesMs.append(Self.durationMilliseconds(start.duration(to: clock.now)))
            }
        }

        let sorted = samplesMs.sorted()
        let medianMs = Self.percentile(0.50, sortedValues: sorted)
        let p95Ms = Self.percentile(0.95, sortedValues: sorted)
        print(
            String(
                format: "BENCHMARK_LAYOUT_SETTLED count=%d median_ms=%.2f p95_ms=%.2f",
                sorted.count,
                medianMs,
                p95Ms
            )
        )

        // Verify zero reloads and full DOM/scroll/media continuity.
        let finalWebView = try XCTUnwrap(engine.activeWebView)
        let finalToken = try await evaluateString("window.__loadToken", in: finalWebView)
        let finalDraft = try await evaluateString("document.getElementById('draft').value", in: finalWebView)
        let finalScrollY = try await evaluateDouble("window.scrollY", in: finalWebView)
        let stillPlaying = try await evaluateBool("window.__isPlaying()", in: finalWebView)
        let finalCurrentTime = try await evaluateDouble("window.__currentTime()", in: finalWebView)
        let stats = try await fixtures.originA.fetchStats()

        XCTAssertEqual(ObjectIdentifier(finalWebView), initialIdentity)
        XCTAssertEqual(engine.registry.loadCount(for: tabID), 1)
        XCTAssertEqual(stats.requestCount(forPath: "/media-continuity"), 1)
        XCTAssertEqual(finalToken, initialToken)
        XCTAssertEqual(finalDraft, "sequoia-media-draft-33")
        XCTAssertGreaterThanOrEqual(finalScrollY, 550)
        XCTAssertTrue(stillPlaying, "Silent HTML5 audio must remain playing across 20 layout cycles")
        XCTAssertGreaterThan(finalCurrentTime, 0)
        XCTAssertEqual(engine.activeTabID, tabID)
        XCTAssertEqual(engine.activeTab.title, initialTitle)
    }

    // MARK: - A32: 10,000 History + 1,000 Bookmarks + 100 Queries Search Benchmark

    func testA32TenThousandHistoryOneThousandBookmarksSearchBenchmark() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p31-a32-bench")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let db = try makeTrackedDatabase(at: dbURL)

        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: spaceID, storage: db)
        await engine.persistSessionNow()

        // Seed 10,000 history entries + 1,000 bookmarks in a single transaction, then rebuild FTS5 indexes.
        let spaceIDString = spaceID.uuidString
        let baseTimestamp = Date().timeIntervalSince1970 - 100_000
        try await db.executeTestWrite { database in
            let topics = [
                "swift-6-concurrency", "webkit-sandbox", "sqlite-fts5", "café-notes",
                "macos-appkit", "design-tokens", "oauth-popup", "audio-graph",
                "metal-compositing", "privacy-boundary",
            ]
            for i in 0..<10_000 {
                let topic = topics[i % topics.count]
                let url = "https://bench\(i % 250).example.test/\(topic)/article-\(i)"
                let title = "Sequoia Benchmark \(topic) Entry \(i)"
                try database.execute(
                    sql: """
                    INSERT INTO history_entries(spaceId, url, title, visitCount, lastVisitedAt)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    arguments: [spaceIDString, url, title, (i % 5) + 1, baseTimestamp + Double(i)]
                )
            }
            for b in 0..<1_000 {
                let topic = topics[b % topics.count]
                let url = "https://bookmark\(b).example.test/\(topic)/guide-\(b)"
                let title = "Starred \(topic) Bookmark Guide \(b)"
                try database.execute(
                    sql: """
                    INSERT INTO bookmarks(spaceId, title, url, isStartFavorite, sortOrder, createdAt)
                    VALUES (?, ?, ?, 0, ?, ?)
                    """,
                    arguments: [spaceIDString, title, url, b, baseTimestamp + Double(b)]
                )
            }
        }
        try await db.rebuildFTSIndexes()
        await engine.refreshSpaceMetadata()

        // Build 100 diverse synthetic queries (Unicode, punctuation, URL fragments, bookmark-only tokens, prefixes).
        let queryTemplates = [
            "swift-6", "webkit", "fts5", "café", "appkit",
            "tokens", "oauth", "audio", "compositing", "privacy",
            "Bookmark Guide 42", "article-9999", "bench12.example", "Starred webkit", "Entry 5000",
            "swift-6-concurrency", "privacy-boundary", "café-notes", "guide-100", "Sequoia Benchmark",
        ]
        let queries: [String] = (0..<100).map { idx in
            queryTemplates[idx % queryTemplates.count]
        }

        let matcher = CommandSearchEngine()
        let openTabs = engine.activeVisibleTabs
        let favorites = engine.activeSpaceFavorites
        let activeIdentity = engine.activeTab.identity
        let searchConfig = engine.settings.searchProvider

        // 5 warm-up queries excluded from benchmark stats.
        for warmQuery in queries.prefix(5) {
            _ = await engine.searchCommandsAsync(query: warmQuery, openInNewTab: false)
        }

        let clock = ContinuousClock()
        var sqlDecodeMs: [Double] = []
        var fuzzyRankMs: [Double] = []
        var e2eMs: [Double] = []
        sqlDecodeMs.reserveCapacity(100)
        fuzzyRankMs.reserveCapacity(100)
        e2eMs.reserveCapacity(100)

        for query in queries {
            // 1. SQLite FTS query + decode latency.
            let sqlStart = clock.now
            let dbHist = try await db.searchHistory(spaceID: spaceID, query: query, limit: 20)
            let dbBms = try await db.searchBookmarks(spaceID: spaceID, query: query, limit: 15)
            sqlDecodeMs.append(Self.durationMilliseconds(sqlStart.duration(to: clock.now)))

            // 2. In-memory fuzzy ranking + exact URL deduplication + open-tab precedence.
            let rankStart = clock.now
            let ranked = matcher.search(
                query: query,
                openTabs: openTabs,
                favorites: favorites,
                bookmarks: dbBms,
                history: dbHist,
                activeIdentity: activeIdentity,
                openInNewTab: false,
                searchConfig: searchConfig
            )
            fuzzyRankMs.append(Self.durationMilliseconds(rankStart.duration(to: clock.now)))
            XCTAssertFalse(ranked.isEmpty, "Expected non-empty ranked results for query '\(query)'")

            // 3. End-to-end BrowserEngine.searchCommandsAsync.
            let e2eStart = clock.now
            let e2eResults = await engine.searchCommandsAsync(query: query, openInNewTab: false)
            e2eMs.append(Self.durationMilliseconds(e2eStart.duration(to: clock.now)))
            XCTAssertFalse(e2eResults.isEmpty)
        }

        let sortedSQL = sqlDecodeMs.sorted()
        let sortedRank = fuzzyRankMs.sorted()
        let sortedE2E = e2eMs.sorted()

        print(
            String(
                format: "BENCHMARK_SEARCH_10K_1K sql_decode_median_ms=%.2f sql_decode_p95_ms=%.2f fuzzy_rank_median_ms=%.2f fuzzy_rank_p95_ms=%.2f e2e_median_ms=%.2f e2e_p95_ms=%.2f",
                Self.percentile(0.50, sortedValues: sortedSQL),
                Self.percentile(0.95, sortedValues: sortedSQL),
                Self.percentile(0.50, sortedValues: sortedRank),
                Self.percentile(0.95, sortedValues: sortedRank),
                Self.percentile(0.50, sortedValues: sortedE2E),
                Self.percentile(0.95, sortedValues: sortedE2E)
            )
        )
    }

    // MARK: - A36: 50 Resident-Tab Switches Latency Benchmark

    func testA36FiftyResidentTabSwitchesBenchmark() async throws {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let (engine, host, window) = makeHostedShell(
            spaces: spaces,
            activeSpaceID: spaceID,
            windowSize: NSSize(width: 1180, height: 760)
        )

        let paths = ["/page-a", "/page-b", "/", "/find-page", "/storage", "/echo-ua"]
        var tabIDs: [UUID] = []
        tabIDs.reserveCapacity(paths.count)

        for (idx, path) in paths.enumerated() {
            let url = fixtures.originA.url(for: path)
            if idx == 0 {
                engine.navigate(input: url.absoluteString)
                tabIDs.append(engine.activeTabID)
            } else {
                let tab = engine.openNewTab(in: .space(spaceID), url: url, activate: true)
                tabIDs.append(tab.id)
            }
            await pumpShellLayout(in: host, window: window)
            try await waitForNavigation(on: engine, expectedPercentEncodedPath: path)
        }

        XCTAssertEqual(engine.registry.liveWebViewCount, 6)

        // 6 warm-up resident switches excluded from measurements.
        let displayLinkWaiter = DisplayLinkFrameWaiter()
        for i in 0..<6 {
            engine.selectTab(id: tabIDs[i % tabIDs.count])
            host.needsLayout = true
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
        }

        // Probe whether this hosted window receives real CADisplayLink display-refresh callbacks.
        let displayLinkProbeSucceeded = displayLinkWaiter.waitForNextFrame(on: window, timeoutSeconds: 0.1)

        // Measure 50 resident-tab switches across 4 honest stages (A83):
        // 1. select_model (pure BrowserEngine.selectTab)
        // 2. layout (SwiftUI/AppKit layout pass)
        // 3. commit_display (window.displayIfNeeded + CATransaction.flush)
        // 4. display_link_presented (real macOS 15 NSWindow.displayLink callback; never faked)
        let clock = ContinuousClock()
        var selectModelSamplesMs: [Double] = []
        var layoutSamplesMs: [Double] = []
        var commitDisplaySamplesMs: [Double] = []
        var displayLinkSamplesMs: [Double] = []
        selectModelSamplesMs.reserveCapacity(50)
        layoutSamplesMs.reserveCapacity(50)
        commitDisplaySamplesMs.reserveCapacity(50)
        displayLinkSamplesMs.reserveCapacity(50)

        var displayLinkAvailable = displayLinkProbeSucceeded
        var displayLinkFiredCount = 0

        for i in 0..<50 {
            let targetID = tabIDs[(i + 1) % tabIDs.count]
            let start = clock.now
            autoreleasepool {
                engine.selectTab(id: targetID)
                selectModelSamplesMs.append(Self.durationMilliseconds(start.duration(to: clock.now)))

                host.needsLayout = true
                window.layoutIfNeeded()
                host.layoutSubtreeIfNeeded()
                layoutSamplesMs.append(Self.durationMilliseconds(start.duration(to: clock.now)))

                window.displayIfNeeded()
                CATransaction.flush()
                commitDisplaySamplesMs.append(Self.durationMilliseconds(start.duration(to: clock.now)))

                if displayLinkAvailable {
                    if displayLinkWaiter.waitForNextFrame(on: window, timeoutSeconds: 0.1) {
                        displayLinkFiredCount += 1
                        displayLinkSamplesMs.append(Self.durationMilliseconds(start.duration(to: clock.now)))
                    } else if displayLinkFiredCount == 0 {
                        // Window cannot receive live CADisplayLink callbacks offscreen; stop waiting rather than faking.
                        displayLinkAvailable = false
                    }
                }
            }
        }

        // Verify zero evicted reloads across all 6 resident tabs.
        var extraReloads = 0
        for tabID in tabIDs {
            let loads = engine.registry.loadCount(for: tabID)
            if loads > 1 { extraReloads += (loads - 1) }
            XCTAssertEqual(loads, 1, "Resident tab switch must never trigger a reload")
        }

        let refreshHz = window.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? 0
        let sortedSelectModel = selectModelSamplesMs.sorted()
        let sortedLayout = layoutSamplesMs.sorted()
        let sortedCommitDisplay = commitDisplaySamplesMs.sorted()

        let displayLinkStatus: String
        let displayLinkMedianStr: String
        let displayLinkP95Str: String
        if displayLinkSamplesMs.count == 50 {
            let sortedDL = displayLinkSamplesMs.sorted()
            displayLinkStatus = "LIVE_CADISPLAYLINK"
            displayLinkMedianStr = String(format: "%.2f", Self.percentile(0.50, sortedValues: sortedDL))
            displayLinkP95Str = String(format: "%.2f", Self.percentile(0.95, sortedValues: sortedDL))
        } else if !displayLinkSamplesMs.isEmpty {
            let sortedDL = displayLinkSamplesMs.sorted()
            displayLinkStatus = "PARTIAL_\(displayLinkSamplesMs.count)_OF_50"
            displayLinkMedianStr = String(format: "%.2f", Self.percentile(0.50, sortedValues: sortedDL))
            displayLinkP95Str = String(format: "%.2f", Self.percentile(0.95, sortedValues: sortedDL))
        } else {
            displayLinkStatus = "UNAVAILABLE_OFFSCREEN"
            displayLinkMedianStr = "NA"
            displayLinkP95Str = "NA"
        }

        print(
            String(
                format: "BENCHMARK_TAB_SWITCH_50 count=%d reloads=%d refresh_hz=%d select_model_median_ms=%.2f select_model_p95_ms=%.2f layout_median_ms=%.2f layout_p95_ms=%.2f commit_display_median_ms=%.2f commit_display_p95_ms=%.2f display_link_status=%@ display_link_presented_median_ms=%@ display_link_presented_p95_ms=%@",
                sortedCommitDisplay.count,
                extraReloads,
                refreshHz,
                Self.percentile(0.50, sortedValues: sortedSelectModel),
                Self.percentile(0.95, sortedValues: sortedSelectModel),
                Self.percentile(0.50, sortedValues: sortedLayout),
                Self.percentile(0.95, sortedValues: sortedLayout),
                Self.percentile(0.50, sortedValues: sortedCommitDisplay),
                Self.percentile(0.95, sortedValues: sortedCommitDisplay),
                displayLinkStatus,
                displayLinkMedianStr,
                displayLinkP95Str
            )
        )
    }

    // MARK: - A86: Default System WebKit vs Sequoia WebViewRegistry Capability Baseline

    func testA86WebKitEngineCapabilitiesMatchSystemWebKitWithTruthfulSequoiaUA() async throws {
        // 1. Default system WKWebView using a non-persistent store (never touches personal default store).
        let systemConfig = WKWebViewConfiguration()
        systemConfig.websiteDataStore = .nonPersistent()
        let systemWebView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768), configuration: systemConfig)
        defer {
            systemWebView.stopLoading()
            systemWebView.removeFromSuperview()
        }

        let echoUAURL = fixtures.originA.url(for: "/echo-ua")
        let storageURL = fixtures.originA.url(for: "/storage")

        systemWebView.load(URLRequest(url: echoUAURL))
        try await waitForRawWebView(systemWebView, expectedPath: "/echo-ua")
        let systemUA = try await evaluateString("document.getElementById('ua').textContent", in: systemWebView)

        // 2. Sequoia WebViewRegistry WKWebView using a disposable Space UUID.
        let engine = makeDisposableEngine()
        engine.navigate(input: echoUAURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/echo-ua")
        let sequoiaWebView = try XCTUnwrap(engine.activeWebView)
        let sequoiaUA = try await evaluateString("document.getElementById('ua').textContent", in: sequoiaWebView)

        // Extract AppleWebKit/<version> engine token from both UAs and assert exact parity.
        let systemEngineToken = try XCTUnwrap(
            Self.firstRegexMatch(pattern: #"AppleWebKit/[0-9.]+"#, in: systemUA),
            "System WKWebView UA missing AppleWebKit version: \(systemUA)"
        )
        let sequoiaEngineToken = try XCTUnwrap(
            Self.firstRegexMatch(pattern: #"AppleWebKit/[0-9.]+"#, in: sequoiaUA),
            "Sequoia WKWebView UA missing AppleWebKit version: \(sequoiaUA)"
        )
        XCTAssertEqual(
            sequoiaEngineToken,
            systemEngineToken,
            "Sequoia WebViewRegistry must use the exact system AppleWebKit engine version"
        )
        XCTAssertTrue(sequoiaUA.contains("SequoiaBrowser/0.1.0"), "Expected truthful SequoiaBrowser/0.1.0 token")
        XCTAssertFalse(sequoiaUA.contains("Safari/"), "Must not spoof Safari/")
        XCTAssertFalse(sequoiaUA.contains("Chrome/"), "Must not spoof Chrome/")
        XCTAssertFalse(sequoiaUA.contains("Firefox/"), "Must not spoof Firefox/")
        XCTAssertTrue(
            sequoiaWebView.configuration.preferences.isElementFullscreenEnabled,
            "Element fullscreen must remain enabled in Sequoia WebViewRegistry"
        )

        // 3. Compare JS, cookies, localStorage, IndexedDB, and fetch() parity on /storage.
        systemWebView.load(URLRequest(url: storageURL))
        try await waitForRawWebView(systemWebView, expectedPath: "/storage")
        engine.navigate(input: storageURL.absoluteString)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")

        let capabilityScript = """
        const storageRes = await window.sequoiaStorage.writeAll(token);
        const fetchRes = await fetch('/echo-ua');
        return {
          cookie: storageRes.cookie,
          localStorage: storageRes.localStorage,
          indexedDB: storageRes.indexedDB,
          fetchOK: fetchRes.ok
        };
        """

        let sysCapsRaw = try await systemWebView.callAsyncJavaScript(
            capabilityScript,
            arguments: ["token": "sys-cap-a86"],
            in: nil,
            contentWorld: .page
        )
        let sysCaps = try XCTUnwrap(sysCapsRaw as? [String: Any])
        XCTAssertEqual(sysCaps["cookie"] as? String, "sys-cap-a86")
        XCTAssertEqual(sysCaps["localStorage"] as? String, "sys-cap-a86")
        XCTAssertEqual(sysCaps["indexedDB"] as? String, "sys-cap-a86")
        XCTAssertEqual(sysCaps["fetchOK"] as? Bool, true)

        let seqCapsRaw = try await sequoiaWebView.callAsyncJavaScript(
            capabilityScript,
            arguments: ["token": "seq-cap-a86"],
            in: nil,
            contentWorld: .page
        )
        let seqCaps = try XCTUnwrap(seqCapsRaw as? [String: Any])
        XCTAssertEqual(seqCaps["cookie"] as? String, "seq-cap-a86")
        XCTAssertEqual(seqCaps["localStorage"] as? String, "seq-cap-a86")
        XCTAssertEqual(seqCaps["indexedDB"] as? String, "seq-cap-a86")
        XCTAssertEqual(seqCaps["fetchOK"] as? Bool, true)
    }

    // MARK: - Helpers

    private func waitForRawWebView(
        _ webView: WKWebView,
        expectedPath: String,
        timeout: TimeInterval = 15.0
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !webView.isLoading,
               let url = webView.url,
               url.path == expectedPath
            {
                let ready = (try? await webView.evaluateJavaScript("document.readyState") as? String) ?? ""
                if ready == "complete" {
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out waiting for raw WKWebView to finish loading \(expectedPath)")
    }

    private static func firstRegexMatch(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text)
        else {
            return nil
        }
        return String(text[range])
    }

    private func makeTrackedDatabase(at url: URL) throws -> BrowserDatabase {
        let db = try BrowserDatabase(databaseURL: url)
        trackedDatabases.append(db)
        return db
    }

    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SequoiaPhase31Tests", isDirectory: true)
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        temporaryDirectories.append(dir)
        return dir
    }

    private func makeDisposableEngine(
        spaces: [BrowserSpace] = BrowserSpace.makeDisposableTestSeeds(),
        activeSpaceID: UUID? = nil,
        storage: BrowserStorageManaging = NoOpBrowserStorage(),
        settings: BrowserSettings = .default
    ) -> BrowserEngine {
        XCTAssertTrue(
            BrowserSpace.productionSeedIDs.isDisjoint(with: Set(spaces.map(\.id))),
            "Phase 3.1 tests must exclusively use disposable Space UUIDs"
        )
        for space in spaces where !disposableSpaceIDs.contains(space.id) {
            disposableSpaceIDs.append(space.id)
        }
        let resolvedActiveID = activeSpaceID ?? spaces[0].id
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let tabStore = TabStore(spaces: spaces, activeSpaceID: resolvedActiveID)
        let engine = BrowserEngine(
            runtime: runtime,
            tabStore: tabStore,
            registry: WebViewRegistry(runtime: runtime),
            urlResolver: URLResolver(),
            commandSearch: CommandSearchEngine(),
            storage: storage,
            settings: settings
        )
        activeEngines.append(engine)
        return engine
    }

    private func makeHostedShell(
        spaces: [BrowserSpace],
        activeSpaceID: UUID,
        storage: BrowserStorageManaging = NoOpBrowserStorage(),
        settings: BrowserSettings = .default,
        windowSize: NSSize = NSSize(width: 1180, height: 760)
    ) -> (BrowserEngine, NSHostingView<Phase31ShellTestHostView>, NSWindow) {
        containerView?.detachIfCurrentlyHosting()
        testWindow?.contentView = nil
        testWindow?.close()

        let engine = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: activeSpaceID,
            storage: storage,
            settings: settings
        )
        let state = Phase31ShellHostState()
        let host = NSHostingView(rootView: Phase31ShellTestHostView(engine: engine, hostState: state))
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

        return (engine, host, window)
    }

    private func openAuthOpenerTab(
        engine: BrowserEngine,
        url: URL
    ) async throws -> (UUID, WKWebView) {
        let openerTab = engine.openNewTab(in: .space(engine.activeSpaceID), url: url, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/opener")
        let openerView = try XCTUnwrap(engine.activeWebView)
        openerView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        return (openerTab.id, openerView)
    }

    private func triggerPopup(
        js: String,
        openerID: UUID,
        openerView: WKWebView,
        engine: BrowserEngine
    ) async throws -> UUID {
        let existingIDs = Set(engine.tabs.map(\.id))
        _ = try await openerView.evaluateJavaScript(js)
        try await waitUntil(timeout: 10.0, description: "popup created for '\(js)'") {
            engine.tabs.contains(where: { !existingIDs.contains($0.id) })
        }
        let popupTab = try XCTUnwrap(engine.tabs.first(where: { !existingIDs.contains($0.id) }))
        XCTAssertEqual(popupTab.openerTabID, openerID)
        return popupTab.id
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

    private func settlePresentedFrame(in hostingView: NSView, window: NSWindow) {
        autoreleasepool {
            hostingView.needsLayout = true
            window.layoutIfNeeded()
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.002))
            window.layoutIfNeeded()
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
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

    private func evaluateDouble(_ expression: String, in webView: WKWebView) async throws -> Double {
        let result = try await webView.evaluateJavaScript(expression)
        if let num = result as? NSNumber {
            return num.doubleValue
        }
        XCTFail("Expected Double from JS '\(expression)', got \(String(describing: result))")
        return 0
    }

    private static func durationMilliseconds(_ duration: Duration) -> Double {
        let comps = duration.components
        return Double(comps.seconds) * 1_000.0 + Double(comps.attoseconds) / 1_000_000_000_000_000.0
    }

    private static func percentile(_ p: Double, sortedValues: [Double]) -> Double {
        guard !sortedValues.isEmpty else { return 0 }
        let clamped = min(1.0, max(0.0, p))
        let index = Int((Double(sortedValues.count - 1) * clamped).rounded(.toNearestOrAwayFromZero))
        return sortedValues[index]
    }
}
