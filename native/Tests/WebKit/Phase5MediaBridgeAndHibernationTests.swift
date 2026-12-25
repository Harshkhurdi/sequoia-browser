import Foundation
import WebKit
import XCTest
@testable import SequoiaBrowser

@MainActor
final class Phase5MediaBridgeAndHibernationTests: XCTestCase {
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

    func testMediaBridgeStrictPayloadValidationBoundsAndRateLimiting() {
        let coordinator = MediaBridgeCoordinator()
        let tabID = UUID()
        let spaceID = UUID()
        let identity = BrowsingIdentity.space(spaceID)
        let pageURL = URL(string: "http://127.0.0.1:8765/watch?v=demo")!
        let origin = "http://127.0.0.1:8765"
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        func makeValidPayload(overrides: [String: Any] = [:]) -> [String: Any] {
            var base: [String: Any] = [
                "type": "state",
                "origin": origin,
                "documentGeneration": 1,
                "title": "Sequoia Focus Clip",
                "isPlaying": true,
                "isMuted": false,
                "volume": 0.75,
                "currentTime": 12.5,
                "duration": 180.0,
                "hasVideo": true,
                "videoWidth": 1280,
                "videoHeight": 720,
            ]
            for (k, v) in overrides {
                base[k] = v
            }
            return base
        }

        // 1. Rejects wrong webView.
        if case .rejected = coordinator.validateAndParse(
            payload: makeValidPayload(),
            tabID: tabID,
            identity: identity,
            webViewMatches: false,
            isMainFrame: true,
            expectedWebViewURL: pageURL,
            now: t0
        ) {} else {
            XCTFail("Expected wrong webView to be rejected")
        }

        // 2. Rejects non-main-frame message.
        if case .rejected = coordinator.validateAndParse(
            payload: makeValidPayload(),
            tabID: tabID,
            identity: identity,
            webViewMatches: true,
            isMainFrame: false,
            expectedWebViewURL: pageURL,
            now: t0
        ) {} else {
            XCTFail("Expected non-main-frame payload to be rejected")
        }

        // 3. Rejects non-dictionary payload.
        if case .rejected = coordinator.validateAndParse(
            payload: "not-a-dictionary",
            tabID: tabID,
            identity: identity,
            webViewMatches: true,
            isMainFrame: true,
            expectedWebViewURL: pageURL,
            now: t0
        ) {} else {
            XCTFail("Expected non-dictionary payload to be rejected")
        }

        // 4. Rejects mismatched or spoofed origin.
        if case .rejected = coordinator.validateAndParse(
            payload: makeValidPayload(overrides: ["origin": "https://spoofed.example"]),
            tabID: tabID,
            identity: identity,
            webViewMatches: true,
            isMainFrame: true,
            expectedWebViewURL: pageURL,
            now: t0
        ) {} else {
            XCTFail("Expected mismatched payload origin to be rejected")
        }

        if case .rejected = coordinator.validateAndParse(
            payload: makeValidPayload(),
            tabID: tabID,
            identity: identity,
            webViewMatches: true,
            isMainFrame: true,
            expectedWebViewURL: pageURL,
            frameOrigin: "https://other.example",
            now: t0
        ) {} else {
            XCTFail("Expected mismatched frame security origin to be rejected")
        }

        // 5. Rejects non-boolean isPlaying/isMuted, NaN/Inf/negative currentTime, and out-of-range volume.
        for badPayload in [
            makeValidPayload(overrides: ["isPlaying": 1]),
            makeValidPayload(overrides: ["isMuted": "false"]),
            makeValidPayload(overrides: ["currentTime": Double.nan]),
            makeValidPayload(overrides: ["currentTime": Double.infinity]),
            makeValidPayload(overrides: ["currentTime": -1.0]),
            makeValidPayload(overrides: ["volume": -0.05]),
            makeValidPayload(overrides: ["volume": 1.5]),
            makeValidPayload(overrides: ["volume": Double.nan]),
        ] {
            if case .rejected = coordinator.validateAndParse(
                payload: badPayload,
                tabID: tabID,
                identity: identity,
                webViewMatches: true,
                isMainFrame: true,
                expectedWebViewURL: pageURL,
                now: t0
            ) {} else {
                XCTFail("Expected malformed payload to be rejected: \(badPayload)")
            }
        }

        // 6. Enforces monotonic documentGeneration (rejects stale generation).
        _ = coordinator.advanceDocumentGeneration(for: tabID) // gen = 1
        _ = coordinator.advanceDocumentGeneration(for: tabID) // gen = 2
        if case .rejected = coordinator.validateAndParse(
            payload: makeValidPayload(overrides: ["documentGeneration": 1]),
            tabID: tabID,
            identity: identity,
            webViewMatches: true,
            isMainFrame: true,
            expectedWebViewURL: pageURL,
            now: t0
        ) {} else {
            XCTFail("Expected stale documentGeneration to be rejected")
        }

        // 7. Truncates oversized title cleanly, strips control/bidi chars, and converts NaN/Inf/0 duration to nil.
        let oversizedTitle = "Track\u{202E}\u{0000} " + String(repeating: "A", count: 500)
        for indefiniteDuration in [Double.nan, Double.infinity, 0.0, -10.0] {
            let gen = coordinator.advanceDocumentGeneration(for: tabID)
            let result = coordinator.validateAndParse(
                payload: makeValidPayload(overrides: [
                    "documentGeneration": gen,
                    "title": oversizedTitle,
                    "duration": indefiniteDuration,
                ]),
                tabID: tabID,
                identity: identity,
                webViewMatches: true,
                isMainFrame: true,
                expectedWebViewURL: pageURL,
                frameOrigin: origin,
                now: t0
            )
            if case .accepted(.snapshot(let snap)) = result {
                XCTAssertEqual(snap.title.count, MediaBridgeConfiguration.maxTitleLength)
                XCTAssertFalse(snap.title.contains("\u{202E}"))
                XCTAssertFalse(snap.title.contains("\u{0000}"))
                XCTAssertNil(snap.duration, "Non-finite or <= 0 duration must convert honestly to nil")
                XCTAssertEqual(snap.origin, origin)
                XCTAssertEqual(snap.aspectRatio ?? 0, 1280.0 / 720.0, accuracy: 0.001)
            } else {
                XCTFail("Expected valid snapshot with indefinite duration, got \(result)")
            }
        }

        // 8. Rate-limits progress-only updates (< 0.95s) while allowing immediate state transitions & cleared events.
        let activeGen = coordinator.advanceDocumentGeneration(for: tabID)
        let first = coordinator.validateAndParse(
            payload: makeValidPayload(overrides: ["documentGeneration": activeGen, "currentTime": 10.0]),
            tabID: tabID,
            identity: identity,
            webViewMatches: true,
            isMainFrame: true,
            expectedWebViewURL: pageURL,
            now: t0
        )
        guard case .accepted(.snapshot) = first else {
            XCTFail("Expected first snapshot to be accepted")
            return
        }

        // Progress-only update 0.25s later -> rate-limited!
        let tooSoon = coordinator.validateAndParse(
            payload: makeValidPayload(overrides: ["documentGeneration": activeGen, "currentTime": 10.25]),
            tabID: tabID,
            identity: identity,
            webViewMatches: true,
            isMainFrame: true,
            expectedWebViewURL: pageURL,
            now: t0.addingTimeInterval(0.25)
        )
        XCTAssertEqual(tooSoon, .rateLimited)

        // Play -> Pause transition 0.30s later -> accepted IMMEDIATELY!
        let pauseTransition = coordinator.validateAndParse(
            payload: makeValidPayload(overrides: [
                "documentGeneration": activeGen,
                "currentTime": 10.30,
                "isPlaying": false,
            ]),
            tabID: tabID,
            identity: identity,
            webViewMatches: true,
            isMainFrame: true,
            expectedWebViewURL: pageURL,
            now: t0.addingTimeInterval(0.30)
        )
        if case .accepted(.snapshot(let pausedSnap)) = pauseTransition {
            XCTAssertFalse(pausedSnap.isPlaying)
        } else {
            XCTFail("Expected play/pause transition to bypass progress rate limit, got \(pauseTransition)")
        }

        // Progress-only update 1.0s after previous accepted snapshot -> accepted!
        let afterInterval = coordinator.validateAndParse(
            payload: makeValidPayload(overrides: [
                "documentGeneration": activeGen,
                "currentTime": 11.30,
                "isPlaying": false,
            ]),
            tabID: tabID,
            identity: identity,
            webViewMatches: true,
            isMainFrame: true,
            expectedWebViewURL: pageURL,
            now: t0.addingTimeInterval(1.35)
        )
        guard case .accepted(.snapshot) = afterInterval else {
            XCTFail("Expected progress update after 1.0s interval to be accepted, got \(afterInterval)")
            return
        }

        // Cleared event passes immediately even right after an update.
        let cleared = coordinator.validateAndParse(
            payload: [
                "type": "cleared",
                "origin": origin,
                "documentGeneration": activeGen,
            ],
            tabID: tabID,
            identity: identity,
            webViewMatches: true,
            isMainFrame: true,
            expectedWebViewURL: pageURL,
            now: t0.addingTimeInterval(1.40)
        )
        XCTAssertEqual(cleared, .accepted(.cleared(tabID: tabID, documentGeneration: activeGen)))

        // 9. Command encoder enforces finite bounds and clamps volume.
        XCTAssertNil(MediaBridgeCoordinator.encodeCommandArguments(.setVolume(.nan)))
        XCTAssertNil(MediaBridgeCoordinator.encodeCommandArguments(.seekTo(.infinity)))
        XCTAssertNil(MediaBridgeCoordinator.encodeCommandArguments(.seekBy(.nan)))
        if let clampedVol = MediaBridgeCoordinator.encodeCommandArguments(.setVolume(1.8)) {
            XCTAssertEqual(clampedVol.action, "setVolume")
            XCTAssertEqual(clampedVol.value as? Double, 1.0)
        } else {
            XCTFail("Expected finite volume to encode cleanly")
        }
    }

    func testWeakMediaScriptMessageHandlerAndWKWebViewDeallocateCleanlyOnTabClose() {
        let registry = makeTrackedRegistry()
        let coordinator = MediaBridgeCoordinator()
        registry.mediaBridgeCoordinator = coordinator
        let tab = BrowserTab(identity: .space(UUID()))

        weak var weakWebView: WKWebView?
        weak var weakHandler: WeakMediaScriptMessageHandler?

        autoreleasepool {
            let webView = registry.webView(for: tab)
            coordinator.attach(
                to: webView,
                tabID: tab.id,
                scriptSourceOverride: "window.__sequoiaBridgeTestLoaded = true;"
            )
            weakWebView = webView
            weakHandler = coordinator.installedWeakHandler(for: tab.id)
            XCTAssertNotNil(weakWebView)
            XCTAssertNotNil(weakHandler)

            registry.removeWebView(for: tab.id)
        }

        XCTAssertEqual(registry.liveWebViewCount, 0)
        XCTAssertNil(weakWebView, "WKWebView must deallocate with zero retain cycles after tab close")
        XCTAssertNil(weakHandler, "WeakMediaScriptMessageHandler must deallocate cleanly after tab close")
    }

    func testBrowserEngineWebMediaSnapshotUpdatesTabAudioMuteAndClearsOnLifecycleEvents() {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry
            )
        )

        var receivedSnapshots: [WebMediaSnapshot] = []
        var clearedTabIDs: [UUID] = []
        engine.onWebMediaSnapshot = { receivedSnapshots.append($0) }
        engine.onWebMediaCleared = { clearedTabIDs.append($0) }

        let tab = engine.openNewTab(
            in: .space(spaces[0].id),
            url: URL(string: "http://127.0.0.1:1/media-player")!,
            title: "Media Player"
        )
        XCTAssertTrue(engine.isTabAudioControlAvailable)

        let snapshot = WebMediaSnapshot(
            tabID: tab.id,
            identity: tab.identity,
            documentGeneration: 1,
            origin: "http://127.0.0.1:1",
            title: "Focus Stream",
            isPlaying: true,
            isMuted: false,
            volume: 0.8,
            currentTime: 5.0,
            duration: 120.0,
            hasVideo: true,
            videoWidth: 1920,
            videoHeight: 1080
        )

        engine.handleValidatedMediaSnapshot(snapshot)
        XCTAssertEqual(engine.webMediaSnapshots[tab.id], snapshot)
        XCTAssertEqual(engine.tabStore.tab(withID: tab.id)?.isPlayingAudio, true)
        XCTAssertEqual(engine.tabStore.tab(withID: tab.id)?.isMuted, false)
        XCTAssertEqual(receivedSnapshots, [snapshot])

        // Toggling mute updates tab state and dispatches `.setMuted(true)` to the live tab.
        engine.toggleMute(tabID: tab.id)
        XCTAssertEqual(engine.tabStore.tab(withID: tab.id)?.isMuted, true)

        // Process termination advances generation, clears snapshot, clears audio state, and notifies listener.
        let genBeforeTerm = engine.mediaBridgeCoordinator.currentDocumentGeneration(for: tab.id)
        engine.handleWebContentProcessTerminated(for: tab.id)
        XCTAssertGreaterThan(engine.mediaBridgeCoordinator.currentDocumentGeneration(for: tab.id), genBeforeTerm)
        XCTAssertNil(engine.webMediaSnapshots[tab.id])
        XCTAssertEqual(engine.tabStore.tab(withID: tab.id)?.isPlayingAudio, false)
        XCTAssertTrue(clearedTabIDs.contains(tab.id))
    }

    func testTabHibernationPolicyProtectsAllSafetyConditionsWithInjectedClock() {
        let policy = TabHibernationPolicy(idleThresholdSeconds: 15 * 60)
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let spaceID = UUID()

        func makeIdleTab(
            url: String = "http://127.0.0.1:1/article",
            isPinned: Bool = false,
            isPlayingAudio: Bool = false
        ) -> BrowserTab {
            BrowserTab(
                identity: .space(spaceID),
                isPinned: isPinned,
                isStartPage: false,
                title: "Article",
                url: URL(string: url),
                isPlayingAudio: isPlayingAudio,
                lastActiveAt: baseDate
            )
        }

        // 1. Below 15-minute threshold -> retained.
        let belowThreshold = policy.evaluate(
            TabHibernationInput(
                tab: makeIdleTab(),
                isActiveTab: false,
                hasLiveWebView: true,
                isActivityVerifiedIdle: true,
                autoEvictionEnabled: true
            ),
            now: baseDate.addingTimeInterval(14 * 60 + 59)
        )
        XCTAssertFalse(belowThreshold.isEligibleForEviction)
        XCTAssertTrue(belowThreshold.protectionReasons.contains(.belowIdleThreshold))

        let thirtyMinLater = baseDate.addingTimeInterval(30 * 60)

        // 2. Auto-eviction disabled (default) -> retained even after 30 minutes.
        let disabledEval = policy.evaluate(
            TabHibernationInput(
                tab: makeIdleTab(),
                isActiveTab: false,
                hasLiveWebView: true,
                isActivityVerifiedIdle: true,
                autoEvictionEnabled: false
            ),
            now: thirtyMinLater
        )
        XCTAssertFalse(disabledEval.isEligibleForEviction)
        XCTAssertTrue(disabledEval.protectionReasons.contains(.autoEvictionDisabled))

        // 3. Every individual protection reason retains the tab even after 30 minutes with autoEvictionEnabled = true.
        let activeEval = policy.evaluate(
            TabHibernationInput(
                tab: makeIdleTab(),
                isActiveTab: true,
                hasLiveWebView: true,
                isActivityVerifiedIdle: true,
                autoEvictionEnabled: true
            ),
            now: thirtyMinLater
        )
        XCTAssertFalse(activeEval.isEligibleForEviction)
        XCTAssertTrue(activeEval.protectionReasons.contains(.activeTab))

        let pinnedEval = policy.evaluate(
            TabHibernationInput(
                tab: makeIdleTab(isPinned: true),
                isActiveTab: false,
                hasLiveWebView: true,
                isActivityVerifiedIdle: true,
                autoEvictionEnabled: true
            ),
            now: thirtyMinLater
        )
        XCTAssertFalse(pinnedEval.isEligibleForEviction)
        XCTAssertTrue(pinnedEval.protectionReasons.contains(.pinnedTab))

        let playingSnapshot = WebMediaSnapshot(
            tabID: UUID(),
            identity: .space(spaceID),
            documentGeneration: 1,
            origin: "http://127.0.0.1:1",
            title: "Music",
            isPlaying: true,
            isMuted: false,
            volume: 1.0,
            currentTime: 10,
            duration: 100
        )
        let playingEval = policy.evaluate(
            TabHibernationInput(
                tab: makeIdleTab(),
                isActiveTab: false,
                hasLiveWebView: true,
                mediaSnapshot: playingSnapshot,
                isActivityVerifiedIdle: true,
                autoEvictionEnabled: true
            ),
            now: thirtyMinLater
        )
        XCTAssertFalse(playingEval.isEligibleForEviction)
        XCTAssertTrue(playingEval.protectionReasons.contains(.playingAudioOrMedia))

        let capturingEval = policy.evaluate(
            TabHibernationInput(
                tab: makeIdleTab(),
                isActiveTab: false,
                hasLiveWebView: true,
                isCapturingCameraOrMicrophone: true,
                isActivityVerifiedIdle: true,
                autoEvictionEnabled: true
            ),
            now: thirtyMinLater
        )
        XCTAssertFalse(capturingEval.isEligibleForEviction)
        XCTAssertTrue(capturingEval.protectionReasons.contains(.capturingMedia))

        let downloadEval = policy.evaluate(
            TabHibernationInput(
                tab: makeIdleTab(),
                isActiveTab: false,
                hasLiveWebView: true,
                hasActiveDownloadForIdentity: true,
                isActivityVerifiedIdle: true,
                autoEvictionEnabled: true
            ),
            now: thirtyMinLater
        )
        XCTAssertFalse(downloadEval.isEligibleForEviction)
        XCTAssertTrue(downloadEval.protectionReasons.contains(.activeDownload))

        let formEval = policy.evaluate(
            TabHibernationInput(
                tab: makeIdleTab(),
                isActiveTab: false,
                hasLiveWebView: true,
                hasUnsavedFormInput: true,
                isActivityVerifiedIdle: true,
                autoEvictionEnabled: true
            ),
            now: thirtyMinLater
        )
        XCTAssertFalse(formEval.isEligibleForEviction)
        XCTAssertTrue(formEval.protectionReasons.contains(.unsavedFormInput))

        let authEval = policy.evaluate(
            TabHibernationInput(
                tab: makeIdleTab(url: "https://accounts.google.com/signin/v2"),
                isActiveTab: false,
                hasLiveWebView: true,
                isActivityVerifiedIdle: true,
                autoEvictionEnabled: true
            ),
            now: thirtyMinLater
        )
        XCTAssertFalse(authEval.isEligibleForEviction)
        XCTAssertTrue(authEval.protectionReasons.contains(.activeAuthentication))

        let floatingEval = policy.evaluate(
            TabHibernationInput(
                tab: makeIdleTab(),
                isActiveTab: false,
                hasLiveWebView: true,
                isFloatingVideoSource: true,
                isActivityVerifiedIdle: true,
                autoEvictionEnabled: true
            ),
            now: thirtyMinLater
        )
        XCTAssertFalse(floatingEval.isEligibleForEviction)
        XCTAssertTrue(floatingEval.protectionReasons.contains(.floatingVideoSource))

        let uncertainEval = policy.evaluate(
            TabHibernationInput(
                tab: makeIdleTab(),
                isActiveTab: false,
                hasLiveWebView: true,
                isActivityVerifiedIdle: false,
                autoEvictionEnabled: true
            ),
            now: thirtyMinLater
        )
        XCTAssertFalse(uncertainEval.isEligibleForEviction)
        XCTAssertTrue(uncertainEval.protectionReasons.contains(.uncertainActivity))

        // 4. Verified idle unprotected background tab >= 15 minutes -> eligible!
        let eligibleEval = policy.evaluate(
            TabHibernationInput(
                tab: makeIdleTab(),
                isActiveTab: false,
                hasLiveWebView: true,
                isActivityVerifiedIdle: true,
                autoEvictionEnabled: true
            ),
            now: thirtyMinLater
        )
        XCTAssertTrue(eligibleEval.isEligibleForEviction)
        XCTAssertTrue(eligibleEval.protectionReasons.isEmpty)
    }

    func testBrowserEngineSafeHibernationSweepEvictsOnlyVerifiedIdleUnprotectedTabAndReloadsOnRevisit() {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry
            )
        )

        let pinnedTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/pinned")!,
            title: "Pinned"
        )
        engine.togglePin(tabID: pinnedTab.id)

        let playingTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/playing")!,
            title: "Playing"
        )
        engine.handleValidatedMediaSnapshot(
            WebMediaSnapshot(
                tabID: playingTab.id,
                identity: playingTab.identity,
                documentGeneration: 1,
                origin: "http://127.0.0.1:1",
                title: "Audio",
                isPlaying: true,
                isMuted: false,
                volume: 1.0,
                currentTime: 2,
                duration: 60
            )
        )

        let authTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/oauth/authorize")!,
            title: "Sign In"
        )
        let formTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/form")!,
            title: "Draft Form"
        )
        let floatingTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/video")!,
            title: "Video"
        )
        let unverifiedTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/unverified")!,
            title: "Unverified"
        )
        let idleTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/idle-article")!,
            title: "Idle Article"
        )
        let activeTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/active")!,
            title: "Active"
        )

        // Backdate every tab's `lastActiveAt` to 30 minutes ago.
        let now = Date()
        let past = now.addingTimeInterval(-30 * 60)
        for tab in engine.tabs {
            engine.tabStore.updateTab(id: tab.id) { $0.lastActiveAt = past }
        }
        let verifiedSet: Set<UUID> = [
            pinnedTab.id, playingTab.id, authTab.id, formTab.id, floatingTab.id, idleTab.id, activeTab.id,
        ]
        let liveBefore = registry.liveWebViewCount

        // Sweep with autoEvictionEnabled == false (default) evicts zero tabs.
        let disabledEvicted = engine.runSafeTabHibernationSweep(
            now: now,
            autoEvictionEnabled: false,
            verifiedIdleTabs: verifiedSet,
            unsavedFormTabs: [formTab.id],
            floatingVideoTabID: floatingTab.id
        )
        XCTAssertTrue(disabledEvicted.isEmpty)
        XCTAssertEqual(registry.liveWebViewCount, liveBefore)

        // Sweep with autoEvictionEnabled == true evicts ONLY `idleTab`.
        let evicted = engine.runSafeTabHibernationSweep(
            now: now,
            autoEvictionEnabled: true,
            verifiedIdleTabs: verifiedSet,
            unsavedFormTabs: [formTab.id],
            floatingVideoTabID: floatingTab.id
        )
        XCTAssertEqual(evicted, [idleTab.id])
        XCTAssertEqual(registry.liveWebViewCount, liveBefore - 1)
        XCTAssertNil(registry.existingWebView(for: idleTab.id))

        // All protected tabs stay live!
        for retainedID in [pinnedTab.id, playingTab.id, authTab.id, formTab.id, floatingTab.id, unverifiedTab.id, activeTab.id] {
            XCTAssertNotNil(registry.existingWebView(for: retainedID), "Protected tab must retain live WKWebView")
        }

        // Hibernated tab preserves URL, title, and lazy flag, and reloads cleanly on revisit!
        let hibernatedState = engine.tabStore.tab(withID: idleTab.id)
        XCTAssertEqual(hibernatedState?.url, URL(string: "http://127.0.0.1:1/idle-article")!)
        XCTAssertEqual(hibernatedState?.title, "Idle Article")
        XCTAssertEqual(hibernatedState?.isPendingLazyLoad, true)

        engine.selectTab(id: idleTab.id)
        XCTAssertEqual(engine.activeTabID, idleTab.id)
        XCTAssertFalse(engine.activeTab.isPendingLazyLoad)
        XCTAssertNotNil(registry.existingWebView(for: idleTab.id))
    }

    func testCommandSearchEngineReturnsToggleMusicPlayerForMusicQuery() {
        let searchEngine = CommandSearchEngine()
        let spaceID = UUID()

        for query in ["music", "ambient", "now playing"] {
            let results = searchEngine.search(
                query: query,
                openTabs: [],
                favorites: [],
                bookmarks: [],
                history: [],
                activeIdentity: .space(spaceID),
                openInNewTab: false,
                searchConfig: .default
            )
            let musicAction = results.first(where: { $0.kind == .action && $0.actionID == .toggleMusicPlayer })
            XCTAssertNotNil(musicAction, "Expected .toggleMusicPlayer command for query '\(query)'")
            XCTAssertEqual(musicAction?.title, "Toggle Music Player")
        }
    }
}
