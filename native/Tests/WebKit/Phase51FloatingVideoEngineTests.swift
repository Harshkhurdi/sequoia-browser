import AppKit
import Foundation
import WebKit
import XCTest
@testable import SequoiaBrowser

@MainActor
final class Phase51FloatingVideoEngineTests: XCTestCase {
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

    private func makePlayingVideoSnapshot(
        for tab: BrowserTab,
        origin: String = "http://127.0.0.1:1",
        title: String = "Sequoia Demo Video",
        isPlaying: Bool = true,
        isMuted: Bool = false,
        volume: Double = 0.85,
        currentTime: Double = 15.0,
        duration: Double? = 180.0,
        isLive: Bool = false,
        hasVideo: Bool = true,
        videoWidth: Int = 1280,
        videoHeight: Int = 720,
        isPrimaryCandidate: Bool = true,
        isSystemPiP: Bool = false,
        isUserInitiated: Bool = true
    ) -> WebMediaSnapshot {
        WebMediaSnapshot(
            tabID: tab.id,
            identity: tab.identity,
            documentGeneration: 1,
            origin: origin,
            title: title,
            isPlaying: isPlaying,
            isMuted: isMuted,
            volume: volume,
            currentTime: currentTime,
            duration: duration,
            isLive: isLive,
            hasVideo: hasVideo,
            videoWidth: videoWidth,
            videoHeight: videoHeight,
            isPrimaryCandidate: isPrimaryCandidate,
            isSystemPiP: isSystemPiP,
            isUserInitiated: isUserInitiated,
            canControl: true
        )
    }

    func testFloatingVideoEligibilityGeometryAndSettingsPrivacy() throws {
        // 1. Website eligibility across YouTube URLs, non-YouTube URLs, loopback fixtures, and disallowed schemes.
        let youtubeURLs = [
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://youtube.com/shorts/abc123",
            "https://m.youtube.com/watch?v=live123",
            "https://music.youtube.com/watch?v=music1",
            "https://youtu.be/shortlink",
        ]
        for raw in youtubeURLs {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertTrue(FloatingVideoEligibility.isYouTubeURL(url))
            XCTAssertTrue(FloatingVideoEligibility.isEligibleURL(url, scope: .youtubeOnly))
            XCTAssertTrue(FloatingVideoEligibility.isEligibleURL(url, scope: .allSupported))
        }

        let nonYouTubeURL = URL(string: "https://vimeo.com/123456")!
        XCTAssertFalse(FloatingVideoEligibility.isYouTubeURL(nonYouTubeURL))
        XCTAssertFalse(FloatingVideoEligibility.isEligibleURL(nonYouTubeURL, scope: .youtubeOnly))
        XCTAssertTrue(FloatingVideoEligibility.isEligibleURL(nonYouTubeURL, scope: .allSupported))

        let loopbackFixture = URL(string: "http://127.0.0.1:8765/phase51/youtube-watch")!
        XCTAssertFalse(
            FloatingVideoEligibility.isEligibleURL(loopbackFixture, scope: .youtubeOnly, allowLoopbackYouTubeFixture: false)
        )
        XCTAssertTrue(
            FloatingVideoEligibility.isEligibleURL(loopbackFixture, scope: .youtubeOnly, allowLoopbackYouTubeFixture: true)
        )

        for disallowed in ["file:///tmp/video.mp4", "javascript:alert(1)", "data:text/html,hi"] {
            let url = URL(string: disallowed)
            XCTAssertFalse(FloatingVideoEligibility.isEligibleURL(url, scope: .youtubeOnly))
            XCTAssertFalse(FloatingVideoEligibility.isEligibleURL(url, scope: .allSupported))
        }

        // 2. Geometry: 16:9 default 320x180, 9:16 portrait vertical clamp without stretching, 21:9 ultrawide,
        // resize bounds (240..640 / 45% viewport cap), narrow window clamping, and 4-corner snapping.
        let standardViewport = CGSize(width: 1280, height: 800)
        let landscapeSize = FloatingVideoGeometry.resolvedSize(
            preferredWidth: 320,
            aspectRatio: 16.0 / 9.0,
            viewportSize: standardViewport
        )
        XCTAssertEqual(landscapeSize.width, 320)
        XCTAssertEqual(landscapeSize.height, 180)

        let portraitSize = FloatingVideoGeometry.resolvedSize(
            preferredWidth: 400,
            aspectRatio: 9.0 / 16.0,
            viewportSize: standardViewport
        )
        XCTAssertLessThanOrEqual(portraitSize.height, 800 * 0.52 + 1)
        let portraitRatio = Double(portraitSize.width) / Double(portraitSize.height)
        XCTAssertEqual(portraitRatio, 9.0 / 16.0, accuracy: 0.03, "Portrait video must not stretch")

        let ultrawideSize = FloatingVideoGeometry.resolvedSize(
            preferredWidth: 420,
            aspectRatio: 21.0 / 9.0,
            viewportSize: standardViewport
        )
        XCTAssertEqual(ultrawideSize.width, 420)
        XCTAssertEqual(ultrawideSize.height, 180)

        // 45% viewport width cap on a 1000pt wide viewport -> max width 450pt even when preferredWidth is 640pt.
        let cappedSize = FloatingVideoGeometry.resolvedSize(
            preferredWidth: 640,
            aspectRatio: 16.0 / 9.0,
            viewportSize: CGSize(width: 1000, height: 800)
        )
        XCTAssertEqual(cappedSize.width, 450)

        // Minimum width clamping (below 240 clamps up to 240 on normal viewport).
        let minClamped = FloatingVideoGeometry.resolvedSize(
            preferredWidth: 100,
            aspectRatio: 16.0 / 9.0,
            viewportSize: standardViewport
        )
        XCTAssertEqual(minClamped.width, FloatingVideoSettings.minWidthPt)

        // Narrow window clamping keeps overlay cleanly inside viewport bounds.
        let narrowViewport = CGSize(width: 300, height: 320)
        let narrowSize = FloatingVideoGeometry.resolvedSize(
            preferredWidth: 320,
            aspectRatio: 16.0 / 9.0,
            viewportSize: narrowViewport
        )
        XCTAssertLessThanOrEqual(narrowSize.width, narrowViewport.width - FloatingVideoSettings.edgeInsetPt * 2 + 1)
        let clampedOrigin = FloatingVideoGeometry.clampedOrigin(
            CGPoint(x: 9999, y: -500),
            playerSize: narrowSize,
            viewportSize: narrowViewport
        )
        XCTAssertGreaterThanOrEqual(clampedOrigin.x, FloatingVideoSettings.edgeInsetPt)
        XCTAssertGreaterThanOrEqual(clampedOrigin.y, FloatingVideoSettings.edgeInsetPt)
        XCTAssertLessThanOrEqual(clampedOrigin.x + narrowSize.width, narrowViewport.width)

        // 4-corner snap round-trip.
        for corner in FloatingVideoCorner.allCases {
            let origin = FloatingVideoGeometry.origin(
                for: corner,
                playerSize: landscapeSize,
                viewportSize: standardViewport
            )
            XCTAssertEqual(
                FloatingVideoGeometry.nearestCorner(
                    for: origin,
                    playerSize: landscapeSize,
                    viewportSize: standardViewport
                ),
                corner
            )
        }

        // 3. Settings Codable JSON privacy check: zero URL/title/history/thumbnail/private keys.
        let settingsData = try JSONEncoder().encode(FloatingVideoSettings.default)
        let decodedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: settingsData) as? [String: Any])
        XCTAssertEqual(
            Set(decodedObject.keys),
            [
                "autoShowOnTabSwitch",
                "websiteScope",
                "rememberSizeAndPosition",
                "pauseOnClose",
                "preferredCorner",
                "preferredWidthPt",
            ]
        )
    }

    func testPlayingPrimaryYouTubeVideoAutoFloatsOnTabSwitchAndReturnsCleanly() {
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

        var dispatchedCommands: [(MediaBridgeCommand, UUID)] = []
        engine.onMediaCommandDispatched = { cmd, tabID in
            dispatchedCommands.append((cmd, tabID))
        }

        let videoTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/phase51/youtube-watch")!,
            title: "Sequoia YouTube Fixture"
        )
        let articleTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/article")!,
            title: "Article",
            activate: false
        )

        engine.handleValidatedMediaSnapshot(makePlayingVideoSnapshot(for: videoTab))
        XCTAssertNil(engine.floatingVideoSession, "Active video tab must not float while it is in the foreground")

        // Switch to another tab in the same Space -> activates floating player on the exact same live WKWebView!
        engine.selectTab(id: articleTab.id)
        XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, videoTab.id)
        XCTAssertEqual(engine.floatingVideoSession?.title, "Sequoia Demo Video")
        XCTAssertTrue(engine.floatingVideoWebView === registry.existingWebView(for: videoTab.id))
        XCTAssertTrue(
            dispatchedCommands.contains(where: { $0.0 == .enterFloatingPresentation && $0.1 == videoTab.id })
        )

        // Floating controls dispatch typed bridge commands to the source tab.
        engine.toggleFloatingVideoPlayPause()
        engine.toggleFloatingVideoMute()
        engine.setFloatingVideoVolume(0.4)
        engine.seekFloatingVideo(by: 10)
        engine.seekFloatingVideo(to: 45)
        engine.requestFloatingVideoSystemPiP()

        XCTAssertTrue(dispatchedCommands.contains(where: { $0.0 == .togglePlayPause && $0.1 == videoTab.id }))
        XCTAssertTrue(dispatchedCommands.contains(where: { $0.0 == .setMuted(true) && $0.1 == videoTab.id }))
        XCTAssertTrue(dispatchedCommands.contains(where: { $0.0 == .setVolume(0.4) && $0.1 == videoTab.id }))
        XCTAssertTrue(dispatchedCommands.contains(where: { $0.0 == .seekBy(10) && $0.1 == videoTab.id }))
        XCTAssertTrue(dispatchedCommands.contains(where: { $0.0 == .seekTo(45) && $0.1 == videoTab.id }))
        XCTAssertTrue(dispatchedCommands.contains(where: { $0.0 == .requestSystemPiP && $0.1 == videoTab.id }))

        // Returning to source tab dismisses floating presentation cleanly.
        engine.returnToFloatingVideoSourceTab()
        XCTAssertEqual(engine.activeTabID, videoTab.id)
        XCTAssertNil(engine.floatingVideoSession)
        XCTAssertNil(engine.floatingVideoWebView)
        XCTAssertTrue(
            dispatchedCommands.contains(where: { $0.0 == .exitFloatingPresentation && $0.1 == videoTab.id })
        )
    }

    func testIneligibleMediaAndPrivateTabsNeverAutoActivateFloatingVideo() {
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

        let targetTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/target")!,
            title: "Target"
        )

        func verifyDoesNotFloat(
            url: String = "http://127.0.0.1:1/phase51/youtube-watch",
            snapshotBuilder: (BrowserTab) -> WebMediaSnapshot,
            message: String
        ) {
            let tab = engine.openNewTab(in: .space(engSpace), url: URL(string: url)!, title: "Candidate")
            engine.handleValidatedMediaSnapshot(snapshotBuilder(tab))
            engine.selectTab(id: targetTab.id)
            XCTAssertNil(engine.floatingVideoSession, message)
            engine.closeTab(id: tab.id)
        }

        // 1. Paused video
        verifyDoesNotFloat(
            snapshotBuilder: { makePlayingVideoSnapshot(for: $0, isPlaying: false) },
            message: "Paused video must not auto-float"
        )
        // 2. Ended video
        verifyDoesNotFloat(
            snapshotBuilder: { makePlayingVideoSnapshot(for: $0, isPlaying: true, currentTime: 180.0, duration: 180.0) },
            message: "Ended video must not auto-float"
        )
        // 3. Audio-only
        verifyDoesNotFloat(
            snapshotBuilder: { makePlayingVideoSnapshot(for: $0, hasVideo: false, videoWidth: 0, videoHeight: 0) },
            message: "Audio-only tab must not auto-float"
        )
        // 4. Tiny / non-primary decorative video
        verifyDoesNotFloat(
            snapshotBuilder: { makePlayingVideoSnapshot(for: $0, videoWidth: 80, videoHeight: 45, isPrimaryCandidate: false) },
            message: "Non-primary video must not auto-float"
        )
        // 5. Muted autoplay preview (not user-initiated)
        verifyDoesNotFloat(
            snapshotBuilder: { makePlayingVideoSnapshot(for: $0, isMuted: true, volume: 0, isUserInitiated: false) },
            message: "Muted autoplay preview must not auto-float"
        )
        // 6. Existing system PiP
        verifyDoesNotFloat(
            snapshotBuilder: { makePlayingVideoSnapshot(for: $0, isSystemPiP: true) },
            message: "Video already in system PiP must not auto-float"
        )
        // 7. Non-YouTube site under default `.youtubeOnly` scope
        verifyDoesNotFloat(
            url: "http://127.0.0.1:1/non-youtube-video",
            snapshotBuilder: { makePlayingVideoSnapshot(for: $0) },
            message: "Non-YouTube site must not auto-float under .youtubeOnly scope"
        )

        // 8. Private tab playing YouTube video must NEVER auto-float.
        let privateSessionID = UUID()
        let privateVideoTab = engine.openNewPrivateTab(
            sessionID: privateSessionID,
            url: URL(string: "http://127.0.0.1:1/phase51/youtube-watch")!
        )
        engine.handleValidatedMediaSnapshot(makePlayingVideoSnapshot(for: privateVideoTab))
        _ = engine.openNewPrivateTab(
            sessionID: privateSessionID,
            url: URL(string: "http://127.0.0.1:1/private-other")!
        )
        XCTAssertNil(engine.floatingVideoSession, "Private browsing tabs must never auto-float")
        engine.closeActivePrivateSession()

        // 9. Disabled via `autoShowOnTabSwitch == false`.
        engine.updateFloatingVideoSettings { $0.autoShowOnTabSwitch = false }
        verifyDoesNotFloat(
            snapshotBuilder: { makePlayingVideoSnapshot(for: $0) },
            message: "Floating video must not auto-float when autoShowOnTabSwitch is false"
        )
    }

    func testCloseFloatingVideoPausesSuppressesRePopUntilReturnAndResume() {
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

        var dispatched: [(MediaBridgeCommand, UUID)] = []
        engine.onMediaCommandDispatched = { dispatched.append(($0, $1)) }

        let videoTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/phase51/youtube-watch")!,
            title: "Video"
        )
        let otherTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/other")!,
            title: "Other",
            activate: false
        )
        engine.handleValidatedMediaSnapshot(makePlayingVideoSnapshot(for: videoTab))

        // Activate floating player.
        engine.selectTab(id: otherTab.id)
        XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, videoTab.id)

        // Close floating player -> exits floating presentation, pauses source (`pauseOnClose == true`), keeps tab open.
        dispatched.removeAll()
        engine.closeFloatingVideoPlayer()
        XCTAssertNil(engine.floatingVideoSession)
        XCTAssertNotNil(engine.tabStore.tab(withID: videoTab.id), "Closing floating player must keep source tab open")
        XCTAssertTrue(dispatched.contains(where: { $0.0 == .exitFloatingPresentation && $0.1 == videoTab.id }))
        XCTAssertTrue(dispatched.contains(where: { $0.0 == .pause && $0.1 == videoTab.id }))

        // Returning to source tab while paused (without resuming) and switching away must stay suppressed.
        engine.handleValidatedMediaSnapshot(makePlayingVideoSnapshot(for: videoTab, isPlaying: false))
        engine.selectTab(id: videoTab.id)
        engine.selectTab(id: otherTab.id)
        XCTAssertNil(engine.floatingVideoSession)

        // Returning to source tab and resuming playback clears suppression -> switching away activates again!
        engine.selectTab(id: videoTab.id)
        engine.handleValidatedMediaSnapshot(makePlayingVideoSnapshot(for: videoTab, isPlaying: true))
        engine.selectTab(id: otherTab.id)
        XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, videoTab.id)
    }

    func testSourceCloseNavigationSpaceSwitchPrivateSwitchAndSystemPiPDismissImmediately() {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let designSpace = spaces[1].id
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry
            )
        )

        let videoTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/phase51/youtube-watch")!,
            title: "Video"
        )
        let otherTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/other")!,
            title: "Other",
            activate: false
        )

        func floatVideo() {
            engine.selectTab(id: videoTab.id)
            engine.handleValidatedMediaSnapshot(makePlayingVideoSnapshot(for: videoTab))
            engine.selectTab(id: otherTab.id)
            XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, videoTab.id)
        }

        // 1. Space switch dismisses immediately (strict Space isolation).
        floatVideo()
        engine.selectSpace(id: designSpace)
        XCTAssertNil(engine.floatingVideoSession)
        XCTAssertNil(engine.floatingVideoWebView)

        // 2. Switching into Private Browsing dismisses immediately.
        engine.selectSpace(id: engSpace)
        floatVideo()
        _ = engine.openNewPrivateTab(url: URL(string: "http://127.0.0.1:1/priv")!)
        XCTAssertNil(engine.floatingVideoSession)
        engine.closeActivePrivateSession()

        // 3. Entering system PiP dismisses floating overlay immediately.
        floatVideo()
        engine.handleValidatedMediaSnapshot(makePlayingVideoSnapshot(for: videoTab, isSystemPiP: true))
        XCTAssertNil(engine.floatingVideoSession)

        // 4. Media cleared (e.g. page navigated away from video) dismisses immediately.
        floatVideo()
        engine.handleMediaBridgeCleared(for: videoTab.id)
        XCTAssertNil(engine.floatingVideoSession)

        // 5. Closing source tab dismisses immediately.
        floatVideo()
        engine.closeTab(id: videoTab.id)
        XCTAssertNil(engine.floatingVideoSession)

        // 6. Changing websiteScope from `.allSupported` -> `.youtubeOnly` dismisses non-YouTube floating video.
        engine.updateFloatingVideoSettings { $0.websiteScope = .allSupported }
        let vimeoLikeTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/other-video-site")!,
            title: "Other Video"
        )
        engine.handleValidatedMediaSnapshot(makePlayingVideoSnapshot(for: vimeoLikeTab))
        engine.selectTab(id: otherTab.id)
        XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, vimeoLikeTab.id)

        engine.updateFloatingVideoSettings { $0.websiteScope = .youtubeOnly }
        XCTAssertNil(engine.floatingVideoSession)

        // 7. `resetFloatingVideoPositionAndSize()` restores defaults.
        engine.updateFloatingVideoSettings {
            $0.preferredCorner = .topLeft
            $0.preferredWidthPt = 520
        }
        engine.resetFloatingVideoPositionAndSize()
        XCTAssertEqual(engine.settings.floatingVideo.preferredCorner, .bottomRight)
        XCTAssertEqual(engine.settings.floatingVideo.preferredWidthPt, FloatingVideoSettings.defaultWidthPt)
    }

    func testActiveFloatingVideoSourceTabIsProtectedFromHibernationSweep() {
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

        let videoTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/phase51/youtube-watch")!,
            title: "Floating Video"
        )
        let idleTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/idle")!,
            title: "Idle Tab",
            activate: false
        )
        let activeTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/active")!,
            title: "Active",
            activate: false
        )

        engine.handleValidatedMediaSnapshot(makePlayingVideoSnapshot(for: videoTab))
        engine.selectTab(id: activeTab.id)
        XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, videoTab.id)

        // Pause inside floating player so `.playingAudioOrMedia` is false, verifying `.floatingVideoSource` protects it!
        engine.handleValidatedMediaSnapshot(makePlayingVideoSnapshot(for: videoTab, isPlaying: false, currentTime: 30))
        XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, videoTab.id)

        let now = Date()
        let past = now.addingTimeInterval(-30 * 60)
        for tab in engine.tabs {
            engine.tabStore.updateTab(id: tab.id) { $0.lastActiveAt = past }
        }

        let allIDs = Set(engine.tabs.map(\.id))
        let evaluations = engine.evaluateTabHibernation(
            now: now,
            autoEvictionEnabled: true,
            verifiedIdleTabs: allIDs
        )
        let videoEval = evaluations.first(where: { $0.tabID == videoTab.id })
        XCTAssertEqual(videoEval?.isEligibleForEviction, false)
        XCTAssertTrue(videoEval?.protectionReasons.contains(.floatingVideoSource) == true)

        let evicted = engine.runSafeTabHibernationSweep(
            now: now,
            autoEvictionEnabled: true,
            verifiedIdleTabs: allIDs
        )
        XCTAssertEqual(evicted, [idleTab.id])
        XCTAssertNotNil(registry.existingWebView(for: videoTab.id))
    }

    func testRapidTabSwitchingAndRepeatedFloatCyclesLeaveZeroLeaksOrStaleSessions() {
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

        let videoTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/phase51/youtube-watch")!,
            title: "Video"
        )
        var otherTabs: [BrowserTab] = []
        for idx in 1...20 {
            otherTabs.append(
                engine.openNewTab(
                    in: .space(engSpace),
                    url: URL(string: "http://127.0.0.1:1/tab-\(idx)")!,
                    title: "Tab \(idx)",
                    activate: false
                )
            )
        }

        engine.handleValidatedMediaSnapshot(makePlayingVideoSnapshot(for: videoTab))

        // Rapidly switch across all 20 tabs -> floating video stays anchored cleanly to videoTab.
        for tab in otherTabs {
            engine.selectTab(id: tab.id)
            XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, videoTab.id)
            XCTAssertTrue(engine.floatingVideoWebView === registry.existingWebView(for: videoTab.id))
        }

        // 50 activation / dismissal cycles leave zero stale sessions.
        for cycle in 0..<50 {
            let target = otherTabs[cycle % otherTabs.count]
            engine.selectTab(id: videoTab.id)
            XCTAssertNil(engine.floatingVideoSession)
            engine.handleValidatedMediaSnapshot(makePlayingVideoSnapshot(for: videoTab, currentTime: Double(cycle + 1)))
            engine.selectTab(id: target.id)
            XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, videoTab.id)
            if cycle % 5 == 0 {
                engine.closeFloatingVideoPlayer()
                XCTAssertNil(engine.floatingVideoSession)
            }
        }

        // Close all created tabs -> zero live WebViews and zero floating session.
        let idsToClose = [videoTab.id] + otherTabs.map(\.id)
        for id in idsToClose {
            engine.closeTab(id: id)
        }
        XCTAssertNil(engine.floatingVideoSession)
        XCTAssertNil(engine.floatingVideoWebView)
        XCTAssertEqual(registry.liveWebViewCount, 0)
    }

    func testWebViewContainerPreserveFocusFalseNeverStealsFirstResponder() {
        let registry = makeTrackedRegistry()
        let tab = BrowserTab(identity: .space(UUID()))
        let webView = registry.webView(for: tab)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let textField = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
        let mainContainer = WebViewContainerView(frame: NSRect(x: 0, y: 40, width: 800, height: 560))
        let floatingContainer = WebViewContainerView(frame: NSRect(x: 460, y: 20, width: 320, height: 180))
        host.addSubview(textField)
        host.addSubview(mainContainer)
        host.addSubview(floatingContainer)
        window.contentView = host

        mainContainer.attach(webView, preserveFocus: true)
        window.makeFirstResponder(textField)
        let responderBefore = window.firstResponder

        floatingContainer.attach(webView, preserveFocus: false)
        XCTAssertTrue(webView.superview === floatingContainer)
        XCTAssertTrue(
            window.firstResponder === responderBefore,
            "Attaching a floating WKWebView with preserveFocus: false must never steal keyboard focus"
        )

        registry.removeWebView(for: tab.id)
    }
}
