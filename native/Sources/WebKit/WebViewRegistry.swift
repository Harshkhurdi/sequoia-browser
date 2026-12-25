import AppKit
import Foundation
import QuartzCore
import WebKit

/// Main-actor registry mapping each immutable tab UUID to one live `WKWebView` and its
/// owning `BrowsingIdentity`, plus isolated `WKWebsiteDataStore` instances per Space UUID
/// and per private session UUID.
///
/// Invariants (Contract A & `PRIVACY.md`):
/// - Each persistent `.space(UUID)` uses `WKWebsiteDataStore(forIdentifier: uuid)`.
/// - Each `.privateSession(UUID)` uses a single `WKWebsiteDataStore.nonPersistent()`
///   shared only within that private session and torn down in `destroyPrivateSession(_:)`.
/// - `WKWebViewConfiguration` is constructed with the identity's data store BEFORE first navigation.
/// - Popup windows created via `createWebViewWith configuration:` strictly preserve WebKit's
///   supplied `inheritedConfiguration` and opener identity.
/// - A live `WKWebView` is NEVER moved between browsing identities.
/// - Automatic tab hibernation remains disabled in Phases 1–3.
@MainActor
public final class WebViewRegistry: WebViewRegistryManaging {
    private struct Entry {
        let webView: WKWebView
        let identity: BrowsingIdentity
        var loadCount: Int
    }

    private let runtime: RuntimeEnvironment
    private let allowProductionSpaceIdentifiersInTests: Bool

    private var entries: [UUID: Entry] = [:]
    private var persistentStores: [UUID: WKWebsiteDataStore] = [:]
    private var createdPersistentStoreIDs: Set<UUID> = []
    private var privateStores: [UUID: WKWebsiteDataStore] = [:]
    private var cleanupHandlers: [UUID: @MainActor () -> Void] = [:]

    /// Optional weak reference to the Phase 5 isolated-world `MediaBridgeCoordinator`
    /// so every created `WKWebView` gets attached once and detached deterministically on close.
    public weak var mediaBridgeCoordinator: MediaBridgeCoordinator?

    public init(
        runtime: RuntimeEnvironment = RuntimeEnvironment.detect(),
        allowProductionSpaceIdentifiersInTests: Bool = false
    ) {
        self.runtime = runtime
        self.allowProductionSpaceIdentifiersInTests = allowProductionSpaceIdentifiersInTests
    }

    public var liveWebViewCount: Int {
        entries.count
    }

    public var trackedPersistentStoreIdentifiers: Set<UUID> {
        createdPersistentStoreIDs
    }

    public func dataStore(for identity: BrowsingIdentity) -> WKWebsiteDataStore {
        switch identity {
        case .space(let spaceID):
            if let existing = persistentStores[spaceID] {
                return existing
            }
            if runtime.isDisposableProfile && !allowProductionSpaceIdentifiersInTests {
                precondition(
                    !BrowserSpace.productionSeedIDs.contains(spaceID),
                    "Disposable profiles and automated tests must never instantiate persistent WKWebsiteDataStore with production Space UUIDs (use BrowserSpace.makeDisposableTestSeeds() or UUID())."
                )
            }
            let store = WKWebsiteDataStore(forIdentifier: spaceID)
            persistentStores[spaceID] = store
            createdPersistentStoreIDs.insert(spaceID)
            return store

        case .privateSession(let sessionID):
            if let existing = privateStores[sessionID] {
                return existing
            }
            let store = WKWebsiteDataStore.nonPersistent()
            privateStores[sessionID] = store
            return store
        }
    }

    public func existingWebView(for tabID: UUID) -> WKWebView? {
        entries[tabID]?.webView
    }

    public func identity(for tabID: UUID) -> BrowsingIdentity? {
        entries[tabID]?.identity
    }

    public func tabID(for webView: WKWebView) -> UUID? {
        entries.first(where: { $0.value.webView === webView })?.key
    }

    /// Registers a per-tab teardown closure (KVO observers, message handlers, pending dialog
    /// cancellations) invoked deterministically inside `removeWebView(for:)`.
    public func registerCleanupHandler(for tabID: UUID, handler: @escaping @MainActor () -> Void) {
        cleanupHandlers[tabID] = handler
    }

    public func makeWebViewConfiguration(for identity: BrowsingIdentity) -> WKWebViewConfiguration {
        let fresh = WKWebViewConfiguration()
        fresh.websiteDataStore = dataStore(for: identity)
        fresh.applicationNameForUserAgent = "SequoiaBrowser/\(runtime.identity.shortVersion)"
        fresh.preferences.javaScriptCanOpenWindowsAutomatically = false
        fresh.preferences.isElementFullscreenEnabled = true
        fresh.preferences.isFraudulentWebsiteWarningEnabled = true
        fresh.upgradeKnownHostsToHTTPS = true
        fresh.allowsAirPlayForMediaPlayback = true
        fresh.defaultWebpagePreferences.allowsContentJavaScript = true
        return fresh
    }

    public func webView(
        for tab: BrowserTab,
        inheritedConfiguration: WKWebViewConfiguration? = nil
    ) -> WKWebView {
        if let existing = entries[tab.id] {
            precondition(
                existing.identity == tab.identity,
                "A live WKWebView must never move between browsing identities."
            )
            return existing.webView
        }

        let configuration: WKWebViewConfiguration
        if let inheritedConfiguration {
            // Strictly preserve WebKit's popup configuration (opener process & data store).
            configuration = inheritedConfiguration
        } else {
            configuration = makeWebViewConfiguration(for: tab.identity)
        }

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.pageZoom = tab.pageZoom

        entries[tab.id] = Entry(
            webView: webView,
            identity: tab.identity,
            loadCount: 0
        )
        mediaBridgeCoordinator?.attach(to: webView, tabID: tab.id)
        return webView
    }

    public func removeWebView(for tabID: UUID) {
        if let cleanup = cleanupHandlers.removeValue(forKey: tabID) {
            cleanup()
        }

        guard let entry = entries.removeValue(forKey: tabID) else {
            return
        }

        let webView = entry.webView
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        mediaBridgeCoordinator?.detach(from: webView, tabID: tabID)
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: MediaBridgeConfiguration.messageHandlerName,
            contentWorld: MediaBridgeCoordinator.contentWorld
        )
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.configuration.userContentController.removeAllUserScripts()
        webView.configuration.userContentController.removeAllContentRuleLists()

        if let window = webView.window,
           let responder = window.firstResponder as? NSView,
           responder === webView || responder.isDescendant(of: webView)
        {
            window.makeFirstResponder(nil)
        }

        if let container = webView.superview as? WebViewContainerView {
            container.detachIfCurrentlyHosting(webView)
        } else {
            webView.removeFromSuperview()
        }
        CATransaction.flush()
    }

    public func destroyPrivateSession(_ sessionID: UUID) async {
        let matchingTabIDs = entries.compactMap { tabID, entry in
            entry.identity == .privateSession(sessionID) ? tabID : nil
        }
        for tabID in matchingTabIDs {
            removeWebView(for: tabID)
        }

        if let store = privateStores.removeValue(forKey: sessionID) {
            await store.removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                modifiedSince: .distantPast
            )
        }
    }

    public func clearWebsiteData(for identity: BrowsingIdentity) async {
        let store = dataStore(for: identity)
        await store.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        )
    }

    public func applyContentRuleList(_ ruleList: WKContentRuleList?, to tabID: UUID) {
        guard let webView = entries[tabID]?.webView else {
            return
        }
        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()
        if let ruleList {
            controller.add(ruleList)
        }
    }

    /// Closes all live WebViews belonging to `spaceID`, clears its website data if loaded,
    /// and removes its persistent `WKWebsiteDataStore` identifier from WebKit storage.
    /// In disposable/test profiles, refuses to remove production Space seed identifiers.
    public func removePersistentStore(forSpace spaceID: UUID) async {
        let matchingTabIDs = entries.compactMap { tabID, entry -> UUID? in
            entry.identity == .space(spaceID) ? tabID : nil
        }
        for tabID in matchingTabIDs {
            removeWebView(for: tabID)
        }

        if runtime.isDisposableProfile
            && !allowProductionSpaceIdentifiersInTests
            && BrowserSpace.productionSeedIDs.contains(spaceID)
        {
            persistentStores.removeValue(forKey: spaceID)
            createdPersistentStoreIDs.remove(spaceID)
            return
        }

        if let store = persistentStores.removeValue(forKey: spaceID) {
            await store.removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                modifiedSince: .distantPast
            )
        }
        try? await WKWebsiteDataStore.remove(forIdentifier: spaceID)
        createdPersistentStoreIDs.remove(spaceID)
    }

    /// Releases all live WebViews owned by tracked non-production persistent Space stores,
    /// clears their website data, and removes only those disposable stores from WebKit storage.
    public func removeAllTrackedPersistentStores() async {
        let removableIDs = createdPersistentStoreIDs.filter {
            !BrowserSpace.productionSeedIDs.contains($0)
        }
        guard !removableIDs.isEmpty else {
            return
        }

        let matchingTabIDs = entries.compactMap { tabID, entry -> UUID? in
            guard case .space(let spaceID) = entry.identity, removableIDs.contains(spaceID) else {
                return nil
            }
            return tabID
        }
        for tabID in matchingTabIDs {
            removeWebView(for: tabID)
        }

        for spaceID in removableIDs {
            if let store = persistentStores.removeValue(forKey: spaceID) {
                await store.removeData(
                    ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                    modifiedSince: .distantPast
                )
            }
            try? await WKWebsiteDataStore.remove(forIdentifier: spaceID)
            createdPersistentStoreIDs.remove(spaceID)
        }
    }

    public func loadCount(for tabID: UUID) -> Int {
        entries[tabID]?.loadCount ?? 0
    }

    public func recordCommittedLoad(for tabID: UUID) {
        entries[tabID]?.loadCount += 1
    }
}
