import AppKit
import Foundation
import WebKit
import XCTest
@testable import SequoiaBrowser

@MainActor
final class WebViewRegistryTests: XCTestCase {
    private var registriesToCleanup: [WebViewRegistry] = []

    override func tearDown() async throws {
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

    func testSameTabIDReusesExactSameWKWebViewInstance() {
        let registry = makeTrackedRegistry()
        let tab = BrowserTab(identity: .space(UUID()))

        let first = registry.webView(for: tab)
        let second = registry.webView(for: tab)

        XCTAssertTrue(first === second, "Registry must return the exact same WKWebView for the same tab ID")
        XCTAssertTrue(registry.existingWebView(for: tab.id) === first)
        XCTAssertEqual(registry.liveWebViewCount, 1)

        registry.removeWebView(for: tab.id)
        XCTAssertEqual(registry.liveWebViewCount, 0)
    }

    func testPerSpacePersistentStoresAndPrivateNonPersistentStoresAreIsolated() async {
        let registry = makeTrackedRegistry()
        let spaceA = UUID()
        let spaceB = UUID()
        let privateSession1 = UUID()
        let privateSession2 = UUID()

        let storeA1 = registry.dataStore(for: .space(spaceA))
        let storeA2 = registry.dataStore(for: .space(spaceA))
        let storeB = registry.dataStore(for: .space(spaceB))

        XCTAssertTrue(storeA1 === storeA2, "Same Space UUID must reuse the same persistent store")
        XCTAssertFalse(storeA1 === storeB, "Distinct Space UUIDs must get distinct stores")
        XCTAssertTrue(storeA1.isPersistent)
        XCTAssertTrue(storeB.isPersistent)

        let privateStore1a = registry.dataStore(for: .privateSession(privateSession1))
        let privateStore1b = registry.dataStore(for: .privateSession(privateSession1))
        let privateStore2 = registry.dataStore(for: .privateSession(privateSession2))

        XCTAssertFalse(privateStore1a.isPersistent)
        XCTAssertFalse(privateStore2.isPersistent)
        XCTAssertTrue(privateStore1a === privateStore1b, "Tabs in one private session share one nonpersistent store")
        XCTAssertFalse(privateStore1a === privateStore2, "Separate private sessions must have separate stores")
        XCTAssertFalse(privateStore1a === storeA1)

        let tabA = BrowserTab(identity: .space(spaceA))
        let tabB = BrowserTab(identity: .space(spaceB))
        let privateTab = BrowserTab(identity: .privateSession(privateSession1))

        let viewA = registry.webView(for: tabA)
        let viewB = registry.webView(for: tabB)
        let privateView = registry.webView(for: privateTab)

        XCTAssertTrue(viewA.configuration.websiteDataStore === storeA1)
        XCTAssertTrue(viewB.configuration.websiteDataStore === storeB)
        XCTAssertTrue(privateView.configuration.websiteDataStore === privateStore1a)

        await registry.destroyPrivateSession(privateSession1)
        XCTAssertNil(registry.existingWebView(for: privateTab.id))
        let recreatedPrivateStore = registry.dataStore(for: .privateSession(privateSession1))
        XCTAssertFalse(recreatedPrivateStore === privateStore1a)

        registry.removeWebView(for: tabA.id)
        registry.removeWebView(for: tabB.id)
    }

    func testInheritedPopupConfigurationIsPreservedVerbatim() {
        let registry = makeTrackedRegistry()
        let inherited = WKWebViewConfiguration()
        let customStore = WKWebsiteDataStore.nonPersistent()
        inherited.websiteDataStore = customStore

        let popupTab = BrowserTab(identity: .privateSession(UUID()))
        let popupView = registry.webView(for: popupTab, inheritedConfiguration: inherited)

        XCTAssertTrue(
            popupView.configuration.websiteDataStore === customStore,
            "Popup WKWebView must preserve WebKit's supplied configuration and data store"
        )

        registry.removeWebView(for: popupTab.id)
    }

    func testRemoveWebViewCleansDelegatesObserversAndDeallocatesWKWebView() {
        let registry = makeTrackedRegistry()
        let tab = BrowserTab(identity: .space(UUID()))
        weak var weakWebView: WKWebView?
        var cleanupInvoked = false

        autoreleasepool {
            let webView = registry.webView(for: tab)
            weakWebView = webView
            registry.registerCleanupHandler(for: tab.id) {
                cleanupInvoked = true
            }
            XCTAssertEqual(registry.liveWebViewCount, 1)

            registry.removeWebView(for: tab.id)
            XCTAssertTrue(cleanupInvoked)
            XCTAssertNil(webView.navigationDelegate)
            XCTAssertNil(webView.uiDelegate)
            XCTAssertNil(webView.superview)
        }

        XCTAssertEqual(registry.liveWebViewCount, 0)
        XCTAssertNil(registry.existingWebView(for: tab.id))
        XCTAssertNil(weakWebView, "WKWebView should deallocate with zero retain cycles after removeWebView")
    }

    func testWebViewHostReattachmentPreservesIdentityDoesNotReloadAndOldHostDoesNotDetachMovedView() {
        let registry = makeTrackedRegistry()
        let tab = BrowserTab(identity: .space(UUID()))
        let webView = registry.webView(for: tab)

        let sideContainer = WebViewContainerView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let topContainer = WebViewContainerView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

        // Attach to initial layout host (e.g. Vertical Sidebar).
        sideContainer.attach(webView)
        XCTAssertTrue(webView.superview === sideContainer)
        XCTAssertEqual(registry.loadCount(for: tab.id), 0)

        // Move to a new host (e.g. Compact Top / Classic Top).
        topContainer.attach(webView)
        XCTAssertTrue(webView.superview === topContainer)
        XCTAssertTrue(topContainer.hostedWebView === webView)
        XCTAssertEqual(registry.loadCount(for: tab.id), 0, "Host reattachment must never call load")

        // Dismantling the old container after the view moved must NOT detach it from the new container.
        WebViewHostView.dismantleNSView(sideContainer, coordinator: ())
        XCTAssertTrue(
            webView.superview === topContainer,
            "Dismantling an old host must never detach a WKWebView that moved to a new host"
        )

        registry.removeWebView(for: tab.id)
    }

    func testBrowserEnginePolicyRejectionStartPageBoundaryAndCrashRecovery() {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = BrowserEngine(runtime: runtime, registry: registry)

        XCTAssertTrue(
            engine.spaces.allSatisfy { !BrowserSpace.productionSeedIDs.contains($0.id) },
            "Hosted test BrowserEngine must default to disposable Space UUIDs"
        )

        // Disallowed scheme and credential URLs are rejected without navigating.
        let jsRejection = engine.navigate(input: "javascript:alert(1)")
        XCTAssertEqual(jsRejection, .rejected(.disallowedScheme("javascript")))
        XCTAssertEqual(engine.lastRejectionNotice, .disallowedScheme("javascript"))
        XCTAssertTrue(engine.activeTab.isStartPage)

        // Navigation policy checks (pure unit evaluation, zero network calls)
        XCTAssertEqual(engine.navigationPolicy(for: URL(string: "https://example.org"), isMainFrame: true), .allow)
        XCTAssertEqual(engine.navigationPolicy(for: URL(string: "http://127.0.0.1:8766"), isMainFrame: true), .allow)
        XCTAssertEqual(engine.navigationPolicy(for: URL(string: "about:blank"), isMainFrame: true), .allow)
        XCTAssertEqual(engine.navigationPolicy(for: URL(string: "javascript:alert(1)"), isMainFrame: true), .cancel)
        XCTAssertEqual(engine.navigationPolicy(for: URL(string: "file:///tmp/test"), isMainFrame: true), .cancel)
        XCTAssertEqual(engine.navigationPolicy(for: URL(string: "https://user:pass@example.org"), isMainFrame: true), .cancel)

        // Start Page -> local loopback URL -> Back -> Start Page (no public internet requests)
        let navResult = engine.navigate(input: "http://127.0.0.1:1/docs")
        XCTAssertEqual(navResult, .navigate(URL(string: "http://127.0.0.1:1/docs")!))
        XCTAssertFalse(engine.activeTab.isStartPage)
        XCTAssertTrue(engine.activeTab.hasStartPageBackBoundary)
        XCTAssertTrue(engine.activeTab.effectiveCanGoBack)

        engine.goBack()
        XCTAssertTrue(engine.activeTab.isStartPage)
        XCTAssertTrue(engine.activeTab.hasWebForwardFromStartPage)
        XCTAssertTrue(engine.activeTab.effectiveCanGoForward)
        XCTAssertNil(engine.activeWebView, "activeWebView should be nil while displaying native Start Page")

        // Process termination flags visible recovery banner without auto-reloading.
        engine.navigate(input: "http://127.0.0.1:1/form")
        let activeID = engine.activeTabID
        engine.handleWebContentProcessTerminated(for: activeID)
        XCTAssertTrue(engine.activeTab.isWebContentTerminated)

        // Zoom clamping
        engine.zoomIn()
        XCTAssertEqual(engine.activeTab.pageZoom, 1.1, accuracy: 0.001)
        engine.resetZoom()
        XCTAssertEqual(engine.activeTab.pageZoom, 1.0, accuracy: 0.001)

        // Cleanup
        engine.closeTab(id: activeID)
        XCTAssertNil(registry.existingWebView(for: activeID))
    }

    func testTrackedPersistentStoresAreRecordedAndRemovedWithoutTouchingProductionSeeds() async {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let disposableSpaceA = UUID()
        let disposableSpaceB = UUID()

        XCTAssertFalse(BrowserSpace.productionSeedIDs.contains(disposableSpaceA))
        XCTAssertFalse(BrowserSpace.productionSeedIDs.contains(disposableSpaceB))
        XCTAssertTrue(registry.trackedPersistentStoreIdentifiers.isEmpty)

        let tabA = BrowserTab(identity: .space(disposableSpaceA))
        let tabB = BrowserTab(identity: .space(disposableSpaceB))
        _ = registry.webView(for: tabA)
        _ = registry.webView(for: tabB)

        XCTAssertEqual(registry.trackedPersistentStoreIdentifiers, [disposableSpaceA, disposableSpaceB])
        XCTAssertEqual(registry.liveWebViewCount, 2)
        XCTAssertTrue(registry.trackedPersistentStoreIdentifiers.isDisjoint(with: BrowserSpace.productionSeedIDs))

        await registry.removeAllTrackedPersistentStores()
        XCTAssertEqual(registry.liveWebViewCount, 0)
        XCTAssertTrue(registry.trackedPersistentStoreIdentifiers.isEmpty)
        XCTAssertNil(registry.existingWebView(for: tabA.id))
        XCTAssertNil(registry.existingWebView(for: tabB.id))
    }

    func testOnceCompletionInvokesHandlerStrictlyOnce() {
        var callCount = 0
        var lastValue: Bool?

        let once = OnceCompletion<Bool>(fallback: false) { value in
            callCount += 1
            lastValue = value
        }

        XCTAssertTrue(once.isPending)
        once.complete(with: true)
        once.complete(with: false)
        once.cancel()

        XCTAssertFalse(once.isPending)
        XCTAssertEqual(callCount, 1)
        XCTAssertEqual(lastValue, true)
    }

    func testWebViewConfigurationSetsPublicAppNameWithoutBrowserSpoofing() {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let config = registry.makeWebViewConfiguration(for: .privateSession(UUID()))

        let appName = config.applicationNameForUserAgent ?? ""
        XCTAssertTrue(appName.contains("SequoiaBrowser/"), "Expected SequoiaBrowser/<version> in applicationNameForUserAgent")
        XCTAssertFalse(appName.localizedCaseInsensitiveContains("Safari"))
        XCTAssertFalse(appName.localizedCaseInsensitiveContains("Chrome"))
        XCTAssertFalse(appName.localizedCaseInsensitiveContains("Firefox"))
        XCTAssertFalse(config.preferences.javaScriptCanOpenWindowsAutomatically)
        XCTAssertTrue(config.preferences.isElementFullscreenEnabled)
        XCTAssertTrue(config.allowsAirPlayForMediaPlayback)
    }
}
