import AppKit
import Foundation
import WebKit
import XCTest
@testable import SequoiaBrowser

private final class WeakRef<Object: AnyObject> {
    weak var value: Object?
    init(_ value: Object?) {
        self.value = value
    }
}

@MainActor
final class Phase1BrowserIntegrationTests: XCTestCase {
    private var fixtures: FixtureEnvironment!
    private var testWindow: NSWindow?
    private var containerView: WebViewContainerView?
    private var activeEngine: BrowserEngine?
    private var disposableSpaceIDs: [UUID] = []

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try await FixtureEnvironment.resolve()
        try await fixtures.resetAll()
        disposableSpaceIDs = []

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
        containerView?.detachIfCurrentlyHosting()

        let engineToTeardown = activeEngine
        activeEngine = nil

        if let engine = engineToTeardown {
            let openIDs = engine.tabs.map(\.id)
            for tabID in openIDs {
                engine.registry.removeWebView(for: tabID)
            }
            for spaceID in disposableSpaceIDs {
                await engine.clearWebsiteData(for: .space(spaceID))
            }
        }

        testWindow?.contentView = nil
        testWindow?.close()
        testWindow = nil
        containerView = nil

        // Allow WebKit/AppKit autorelease pools to drain before removing tracked disposable stores.
        await drainMainRunLoop(milliseconds: 50)
        if let engine = engineToTeardown {
            await engine.registry.removeAllTrackedPersistentStores()
        }
        for spaceID in disposableSpaceIDs {
            try? await WKWebsiteDataStore.remove(forIdentifier: spaceID)
        }
        disposableSpaceIDs.removeAll()

        fixtures?.tearDown()
        fixtures = nil
        try await super.tearDown()
    }

    // MARK: - Test 1: Exact Path, Query, Fragment & Percent-Encoding

    func testRealNavigationExactPathQueryFragmentAndPercentEncoding() async throws {
        let engine = makeDisposableEngine()
        let rawInput = "\(fixtures.originA.baseURL.absoluteString)/a%20b?a=1&b=2#sec"

        let resolution = engine.navigate(input: rawInput)
        guard case .navigate(let resolvedURL) = resolution else {
            return XCTFail("Expected .navigate resolution for loopback URL, got \(resolution)")
        }
        XCTAssertEqual(resolvedURL.absoluteString, rawInput)

        attachActiveWebView(from: engine)
        try await waitForNavigation(
            on: engine,
            expectedPercentEncodedPath: "/a%20b",
            expectedFragment: "sec"
        )

        let webView = try XCTUnwrap(engine.activeWebView)
        let rawTarget = try await evaluateString("document.getElementById('raw-target').textContent", in: webView)
        let rawPath = try await evaluateString("document.getElementById('raw-path').textContent", in: webView)
        let rawQuery = try await evaluateString("document.getElementById('raw-query').textContent", in: webView)
        let jsHash = try await evaluateString("window.location.hash", in: webView)

        XCTAssertEqual(rawTarget, "/a%20b?a=1&b=2")
        XCTAssertTrue(rawTarget.contains("%20"), "Expected preserved %20 in wire target")
        XCTAssertFalse(rawTarget.contains("%2520"), "Must never double-encode %20 to %2520")
        XCTAssertEqual(rawPath, "/a%20b")
        XCTAssertEqual(rawQuery, "a=1&b=2")
        XCTAssertEqual(jsHash, "#sec")

        XCTAssertEqual(engine.activeTab.url?.fragment, "sec")
        XCTAssertTrue(engine.activeTab.url?.absoluteString.contains("%20") == true)
        XCTAssertFalse(engine.activeTab.url?.absoluteString.contains("%2520") == true)
    }

    // MARK: - Test 2: Redirect Updates Displayed URL & Host

    func testRedirectUpdatesDisplayedURLAndHost() async throws {
        let engine = makeDisposableEngine()
        let redirectURL = fixtures.originA.url(for: "/redirect")
        let expectedFinalURL = fixtures.originA.url(for: "/redirect-target?from=redirect#done")

        engine.navigate(input: redirectURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(
            on: engine,
            expectedPercentEncodedPath: "/redirect-target",
            expectedFragment: "done"
        )

        let webView = try XCTUnwrap(engine.activeWebView)
        let rawQuery = try await evaluateString("document.getElementById('raw-query').textContent", in: webView)
        let jsHash = try await evaluateString("document.getElementById('location-hash').textContent", in: webView)

        XCTAssertEqual(engine.activeTab.url?.absoluteString, expectedFinalURL.absoluteString)
        XCTAssertEqual(engine.activeDisplayDomain, fixtures.originA.hostAndPort)
        XCTAssertEqual(rawQuery, "from=redirect")
        XCTAssertEqual(jsHash, "#done")
    }

    // MARK: - Test 3: Start Page Back/Forward Boundary With Live WKWebView

    func testStartPageBackForwardBoundaryWithLiveWKWebView() async throws {
        let engine = makeDisposableEngine()

        // Starts on native Start Page.
        XCTAssertTrue(engine.activeTab.isStartPage)
        XCTAssertNil(engine.activeTab.url)
        XCTAssertFalse(engine.activeTab.effectiveCanGoBack)
        XCTAssertFalse(engine.activeTab.effectiveCanGoForward)

        // Start Page -> /page-a
        engine.navigate(input: fixtures.originA.url(for: "/page-a").absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")
        XCTAssertFalse(engine.activeTab.isStartPage)
        XCTAssertTrue(engine.activeTab.hasStartPageBackBoundary)
        XCTAssertTrue(engine.activeTab.effectiveCanGoBack)

        // /page-a -> /page-b
        engine.navigate(input: fixtures.originA.url(for: "/page-b").absoluteString)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-b")
        XCTAssertTrue(engine.activeTab.canGoBack)
        XCTAssertTrue(engine.activeTab.effectiveCanGoBack)

        // goBack() -> /page-a
        engine.goBack()
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")
        XCTAssertEqual(engine.activeTab.url?.path, "/page-a")
        XCTAssertTrue(engine.activeTab.effectiveCanGoBack)
        XCTAssertTrue(engine.activeTab.effectiveCanGoForward)

        // goBack() across boundary -> native Start Page
        engine.goBack()
        XCTAssertTrue(engine.activeTab.isStartPage)
        XCTAssertNil(engine.activeTab.url)
        XCTAssertTrue(engine.activeTab.hasWebForwardFromStartPage)
        XCTAssertFalse(engine.activeTab.effectiveCanGoBack)
        XCTAssertTrue(engine.activeTab.effectiveCanGoForward)

        // goForward() from Start Page -> /page-a
        engine.goForward()
        XCTAssertFalse(engine.activeTab.isStartPage)
        XCTAssertEqual(engine.activeTab.url?.path, "/page-a")
        XCTAssertTrue(engine.activeTab.effectiveCanGoForward)

        // goForward() -> /page-b
        engine.goForward()
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-b")
        XCTAssertEqual(engine.activeTab.url?.path, "/page-b")
        XCTAssertFalse(engine.activeTab.effectiveCanGoForward)
    }

    // MARK: - Test 4: Two Spaces Isolated Cookies, localStorage & IndexedDB on Same Origin

    func testTwoSpacesHaveIsolatedCookiesLocalStorageAndIndexedDBOnSameOrigin() async throws {
        let space1ID = UUID()
        let space2ID = UUID()
        let engine = makeDisposableEngine(spaceIDs: [space1ID, space2ID])
        let storageURL = fixtures.originA.url(for: "/storage")

        // Space 1: load /storage and write space-1-token to cookie, localStorage, IndexedDB.
        engine.selectSpace(id: space1ID)
        engine.navigate(input: storageURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let webView1 = try XCTUnwrap(engine.activeWebView)

        let write1 = try await callStorageFunction("writeAll", argument: "space-1-token", in: webView1)
        XCTAssertEqual(write1["cookie"] as? String, "space-1-token")
        XCTAssertEqual(write1["localStorage"] as? String, "space-1-token")
        XCTAssertEqual(write1["indexedDB"] as? String, "space-1-token")

        // Space 2: load the EXACT SAME origin /storage and confirm zero leakage before writing.
        engine.selectSpace(id: space2ID)
        engine.navigate(input: storageURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let webView2 = try XCTUnwrap(engine.activeWebView)

        XCTAssertTrue(webView1.configuration.websiteDataStore !== webView2.configuration.websiteDataStore)
        XCTAssertEqual(webView1.configuration.websiteDataStore.identifier, space1ID)
        XCTAssertEqual(webView2.configuration.websiteDataStore.identifier, space2ID)

        let initialRead2 = try await callStorageFunction("readAll", argument: nil, in: webView2)
        XCTAssertNil(initialRead2["cookie"] as? String, "Space 2 must not see Space 1 cookies")
        XCTAssertNil(initialRead2["localStorage"] as? String, "Space 2 must not see Space 1 localStorage")
        XCTAssertNil(initialRead2["indexedDB"] as? String, "Space 2 must not see Space 1 IndexedDB")

        // Write distinct token in Space 2.
        let write2 = try await callStorageFunction("writeAll", argument: "space-2-token", in: webView2)
        XCTAssertEqual(write2["cookie"] as? String, "space-2-token")
        XCTAssertEqual(write2["localStorage"] as? String, "space-2-token")
        XCTAssertEqual(write2["indexedDB"] as? String, "space-2-token")

        // Reload Space 1 and verify space-1-token remained intact and isolated.
        engine.selectSpace(id: space1ID)
        attachActiveWebView(from: engine)
        engine.reload()
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let reread1 = try await callStorageFunction("readAll", argument: nil, in: webView1)
        XCTAssertEqual(reread1["cookie"] as? String, "space-1-token")
        XCTAssertEqual(reread1["localStorage"] as? String, "space-1-token")
        XCTAssertEqual(reread1["indexedDB"] as? String, "space-1-token")

        // Reload Space 2 and verify space-2-token remained intact and isolated.
        engine.selectSpace(id: space2ID)
        attachActiveWebView(from: engine)
        engine.reload()
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let reread2 = try await callStorageFunction("readAll", argument: nil, in: webView2)
        XCTAssertEqual(reread2["cookie"] as? String, "space-2-token")
        XCTAssertEqual(reread2["localStorage"] as? String, "space-2-token")
        XCTAssertEqual(reread2["indexedDB"] as? String, "space-2-token")
    }

    // MARK: - Test 5: Popup Creation Preserves Opener BrowsingIdentity & Configuration

    func testPopupCreationPreservesOpenerBrowsingIdentityAndConfiguration() async throws {
        let spaceID = UUID()
        let engine = makeDisposableEngine(spaceIDs: [spaceID])
        let openerTabID = engine.activeTabID

        // Seed Space cookie & localStorage on Origin A before loading /popup-opener.
        engine.navigate(input: fixtures.originA.url(for: "/storage").absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let openerWebView = try XCTUnwrap(engine.activeWebView)
        _ = try await callStorageFunction("writeAll", argument: "popup-space-secret", in: openerWebView)

        engine.navigate(input: fixtures.originA.url(for: "/popup-opener").absoluteString)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/popup-opener")

        // Verify secure production default before allowing script-driven popup in headless test.
        XCTAssertFalse(
            openerWebView.configuration.preferences.javaScriptCanOpenWindowsAutomatically,
            "Production WebView configuration must disallow unsolicited script popups by default"
        )
        openerWebView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

        _ = try await openerWebView.evaluateJavaScript("window.openFixturePopup('/popup-target')")

        try await waitUntil(timeout: 10.0, description: "popup tab created and activated") {
            engine.tabs.count == 2 && engine.activeTabID != openerTabID
        }

        let popupTab = engine.activeTab
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/popup-target")
        let popupWebView = try XCTUnwrap(engine.activeWebView)

        XCTAssertEqual(popupTab.identity, .space(spaceID))
        XCTAssertTrue(popupWebView !== openerWebView)
        XCTAssertTrue(
            popupWebView.configuration.websiteDataStore === openerWebView.configuration.websiteDataStore,
            "Popup WKWebView must inherit opener's exact WKWebsiteDataStore"
        )
        XCTAssertTrue(
            popupWebView.configuration.websiteDataStore !== WKWebsiteDataStore.default(),
            "Popup must never fall back to WKWebsiteDataStore.default()"
        )
        XCTAssertEqual(popupWebView.configuration.websiteDataStore.identifier, spaceID)

        let stateAny = try await popupWebView.evaluateJavaScript("window.getPopupState()")
        let state = try XCTUnwrap(stateAny as? [String: Any])
        XCTAssertEqual(state["hasOpener"] as? Bool, true)
        XCTAssertEqual(state["origin"] as? String, fixtures.originA.baseURL.absoluteString)
        XCTAssertTrue(
            (state["cookies"] as? String ?? "").contains("sequoia_cookie=popup-space-secret"),
            "Popup must share opener Space cookies"
        )
        XCTAssertEqual(state["localStorageToken"] as? String, "popup-space-secret")
    }

    // MARK: - Test 6: Process Termination Recovery Does Not Auto-Resubmit POST Form

    func testProcessTerminationRecoveryDoesNotAutoResubmitPostForm() async throws {
        let engine = makeDisposableEngine()
        try await fixtures.originA.resetStats()

        engine.navigate(input: fixtures.originA.url(for: "/form-post").absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/form-post")
        let webView = try XCTUnwrap(engine.activeWebView)

        let statsBefore = try await fixtures.originA.fetchStats()
        XCTAssertEqual(statsBefore.postSubmissions, 0)

        _ = try await webView.evaluateJavaScript("document.getElementById('post-form').submit()")
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/form-submit")

        let methodText = try await evaluateString("document.getElementById('http-method').textContent", in: webView)
        let bodyText = try await evaluateString("document.getElementById('submitted-body').textContent", in: webView)
        XCTAssertEqual(methodText, "POST")
        XCTAssertTrue(bodyText.contains("payload=sequoia-post-payload"))

        let statsAfterSubmit = try await fixtures.originA.fetchStats()
        XCTAssertEqual(statsAfterSubmit.postSubmissions, 1)

        // Simulate WebContent process termination and verify explicit recovery state with zero auto-POST.
        engine.handleWebContentProcessTerminated(for: engine.activeTabID)
        XCTAssertTrue(engine.activeTab.isWebContentTerminated)
        XCTAssertFalse(engine.activeTab.isLoading)

        await drainMainRunLoop(milliseconds: 300)

        let statsAfterTermination = try await fixtures.originA.fetchStats()
        XCTAssertEqual(
            statsAfterTermination.postSubmissions,
            1,
            "Process termination recovery must never automatically resubmit a POST request"
        )
    }

    // MARK: - Test 7: Tab Switch Preserves Live WKWebView Identity, Scroll & Form State Without Reload

    func testTabSwitchPreservesLiveWebViewIdentityScrollAndFormStateWithoutReload() async throws {
        let engine = makeDisposableEngine()
        try await fixtures.originA.resetStats()

        // Tab A -> /page-a
        let tabAID = engine.activeTabID
        engine.navigate(input: fixtures.originA.url(for: "/page-a").absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")

        let webViewA = try XCTUnwrap(engine.activeWebView)
        let initialLoadID = try await evaluateString("document.getElementById('load-id').textContent", in: webViewA)
        let initialStats = try await fixtures.originA.fetchStats()
        let initialServerPageACount = initialStats.requestCount(forPath: "/page-a")
        let initialRegistryLoadCount = engine.registry.loadCount(for: tabAID)

        XCTAssertEqual(initialServerPageACount, 1)
        XCTAssertEqual(initialRegistryLoadCount, 1)

        // Fill #draft-field and scroll /page-a to y = 600.
        containerView?.layoutSubtreeIfNeeded()
        _ = try await webViewA.evaluateJavaScript(
            """
            (function () {
              const input = document.getElementById('draft-field');
              input.value = 'sequoia-preserved-draft';
              window.scrollTo(0, 600);
              return true;
            })();
            """
        )

        try await waitUntilAsync(timeout: 5.0, description: "page-a scrollY reaches ~600") {
            let y = try await self.evaluateDouble("window.scrollY", in: webViewA)
            return y >= 550
        }
        let scrollBeforeSwitch = try await evaluateDouble("window.scrollY", in: webViewA)
        XCTAssertGreaterThanOrEqual(scrollBeforeSwitch, 550)

        // Open Tab B on /page-b and switch host container to Tab B.
        let tabB = engine.openNewTab(url: fixtures.originA.url(for: "/page-b"), activate: true)
        XCTAssertEqual(engine.activeTabID, tabB.id)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-b")

        // Switch back to Tab A and reattach its live WKWebView.
        engine.selectTab(id: tabAID)
        attachActiveWebView(from: engine)
        containerView?.layoutSubtreeIfNeeded()

        let returnedWebViewA = try XCTUnwrap(engine.activeWebView)
        XCTAssertTrue(returnedWebViewA === webViewA, "Tab switch must preserve exact WKWebView object identity")

        let loadIDAfterSwitch = try await evaluateString("document.getElementById('load-id').textContent", in: returnedWebViewA)
        let draftAfterSwitch = try await evaluateString("document.getElementById('draft-field').value", in: returnedWebViewA)
        let scrollAfterSwitch = try await evaluateDouble("window.scrollY", in: returnedWebViewA)
        let statsAfterSwitch = try await fixtures.originA.fetchStats()

        XCTAssertEqual(loadIDAfterSwitch, initialLoadID, "Switching tabs must not reload /page-a")
        XCTAssertEqual(
            statsAfterSwitch.requestCount(forPath: "/page-a"),
            initialServerPageACount,
            "Server request count for /page-a must stay unchanged across tab switches"
        )
        XCTAssertEqual(
            engine.registry.loadCount(for: tabAID),
            initialRegistryLoadCount,
            "Registry committed load count must stay unchanged across tab switches"
        )
        XCTAssertEqual(draftAfterSwitch, "sequoia-preserved-draft", "Form input draft must be preserved")
        XCTAssertEqual(scrollAfterSwitch, scrollBeforeSwitch, accuracy: 2.0, "Scroll offset must be preserved")
    }

    // MARK: - Test 8: Closing Tab Cleans Up WKWebView and Deallocates

    func testClosingTabCleansUpWebViewAndDeallocates() async throws {
        let engine = makeDisposableEngine()
        let tabID = engine.activeTabID

        engine.navigate(input: fixtures.originA.url(for: "/page-a").absoluteString)
        let weakWebView = attachAndCaptureWeakWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")

        XCTAssertNotNil(weakWebView.value)
        XCTAssertEqual(engine.registry.liveWebViewCount, 1)

        // Close the tab and detach the container (mirroring SwiftUI WebViewHostView update).
        engine.closeTab(id: tabID)
        containerView?.attach(engine.activeWebView)

        XCTAssertEqual(engine.registry.liveWebViewCount, 0)
        XCTAssertTrue(engine.activeTab.isStartPage)

        // Drain MainActor & RunLoop so in-flight KVO observation tasks and autorelease pools flush.
        try await waitUntilAsync(timeout: 5.0, description: "closed WKWebView deallocates") {
            autoreleasepool {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            return weakWebView.value == nil
        }
        XCTAssertNil(weakWebView.value, "Closed tab's WKWebView must deallocate with zero retain cycles")
    }

    // MARK: - Helpers

    private func makeDisposableEngine(spaceIDs: [UUID] = [UUID()]) -> BrowserEngine {
        disposableSpaceIDs.append(contentsOf: spaceIDs)
        let spaces = spaceIDs.enumerated().map { index, id in
            BrowserSpace(
                id: id,
                name: "Test Space \(index + 1)",
                dotColorHexDark: "#60A5FA",
                dotColorHexLight: "#2563EB",
                sortOrder: index
            )
        }
        let tabStore = TabStore(spaces: spaces, activeSpaceID: spaces[0].id)
        let registry = WebViewRegistry()
        let engine = BrowserEngine(
            runtime: RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected),
            tabStore: tabStore,
            registry: registry,
            urlResolver: URLResolver(),
            settings: .default
        )
        self.activeEngine = engine
        return engine
    }

    private func attachActiveWebView(from engine: BrowserEngine) {
        containerView?.attach(engine.activeWebView)
        containerView?.layoutSubtreeIfNeeded()
    }

    /// Captures a weak reference inside a separate stack frame so Debug ARC does not pin a local strong ref.
    private func attachAndCaptureWeakWebView(from engine: BrowserEngine) -> WeakRef<WKWebView> {
        autoreleasepool {
            let live = engine.activeWebView
            containerView?.attach(live)
            containerView?.layoutSubtreeIfNeeded()
            return WeakRef(live)
        }
    }

    private func waitForNavigation(
        on engine: BrowserEngine,
        expectedPercentEncodedPath: String? = nil,
        expectedFragment: String? = nil,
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
               let components = URLComponents(url: liveURL, resolvingAgainstBaseURL: false)
            {
                let pathMatches = expectedPercentEncodedPath.map { components.percentEncodedPath == $0 } ?? true
                let fragmentMatches = expectedFragment.map { liveURL.fragment == $0 } ?? true
                if pathMatches && fragmentMatches {
                    let readyState = (try? await webView.evaluateJavaScript("document.readyState") as? String) ?? ""
                    if readyState == "complete" {
                        return
                    }
                }
            }

            try await Task.sleep(for: .milliseconds(25))
        }

        XCTFail(
            "Timed out waiting for navigation (expectedPath=\(expectedPercentEncodedPath ?? "any"), "
                + "expectedFragment=\(expectedFragment ?? "any"), "
                + "tabURL=\(engine.activeTab.url?.absoluteString ?? "nil"), "
                + "webViewURL=\(engine.activeWebView?.url?.absoluteString ?? "nil"), "
                + "isLoading=\(engine.activeTab.isLoading))"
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
            try await Task.sleep(for: .milliseconds(25))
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
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func evaluateString(_ expression: String, in webView: WKWebView) async throws -> String {
        let result = try await webView.evaluateJavaScript(expression)
        return try XCTUnwrap(result as? String, "Expected String from JS '\(expression)', got \(String(describing: result))")
    }

    private func evaluateDouble(_ expression: String, in webView: WKWebView) async throws -> Double {
        let result = try await webView.evaluateJavaScript(expression)
        if let number = result as? NSNumber {
            return number.doubleValue
        }
        XCTFail("Expected Double from JS '\(expression)', got \(String(describing: result))")
        return 0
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
