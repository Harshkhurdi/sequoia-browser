import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Observation
import QuartzCore
import SwiftUI
import WebKit
import XCTest
@testable import SequoiaBrowser

private final class Phase51WeakRef<Object: AnyObject> {
    weak var value: Object?
    init(_ value: Object?) {
        self.value = value
    }
}

/// Synthesizes valid standards-compliant H.264 `.mp4` test fixtures in memory using native
/// Apple `AVFoundation` (`AVAssetWriter` + `CVPixelBuffer`) — zero external binaries or copyrighted media.
private enum SyntheticMP4Generator {
    enum GeneratorError: Error, LocalizedError {
        case cannotAddInput
        case failedToStartWriting(String)
        case pixelBufferAllocationFailed
        case appendFailed(String)
        case finishFailed(String)

        var errorDescription: String? {
            switch self {
            case .cannotAddInput: return "AVAssetWriter could not add video input."
            case .failedToStartWriting(let msg): return "AVAssetWriter failed to start: \(msg)"
            case .pixelBufferAllocationFailed: return "Could not allocate CVPixelBuffer."
            case .appendFailed(let msg): return "Failed to append video frame: \(msg)"
            case .finishFailed(let msg): return "AVAssetWriter finish failed: \(msg)"
            }
        }
    }

    nonisolated static func generateH264MP4(
        width: Int,
        height: Int,
        durationSeconds: Int = 6,
        fps: Int = 10
    ) async throws -> Data {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SequoiaPhase51MP4Synth", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let outputURL = tempDir.appendingPathComponent("synth-\(width)x\(height)-\(UUID().uuidString).mp4")
        defer {
            try? FileManager.default.removeItem(at: outputURL)
        }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 120_000,
                AVVideoMaxKeyFrameIntervalKey: fps,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264BaselineAutoLevel,
            ],
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false

        let pixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: pixelBufferAttributes
        )

        guard writer.canAdd(input) else {
            throw GeneratorError.cannotAddInput
        }
        writer.add(input)

        guard writer.startWriting() else {
            throw GeneratorError.failedToStartWriting(writer.error?.localizedDescription ?? "unknown")
        }
        writer.startSession(atSourceTime: .zero)

        let totalFrames = max(1, durationSeconds * fps)
        for frameIndex in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }

            var maybeBuffer: CVPixelBuffer?
            if let pool = adaptor.pixelBufferPool {
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &maybeBuffer)
            } else {
                CVPixelBufferCreate(
                    kCFAllocatorDefault,
                    width,
                    height,
                    kCVPixelFormatType_32BGRA,
                    nil,
                    &maybeBuffer
                )
            }

            guard let pixelBuffer = maybeBuffer else {
                throw GeneratorError.pixelBufferAllocationFailed
            }

            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
                let ptr = baseAddress.assumingMemoryBound(to: UInt8.self)
                let blue = UInt8((60 + frameIndex * 3) % 255)
                let green = UInt8((120 + frameIndex * 2) % 255)
                let red: UInt8 = 42
                for y in 0..<height {
                    let row = ptr.advanced(by: y * bytesPerRow)
                    for x in 0..<width {
                        let offset = x * 4
                        row[offset] = blue
                        row[offset + 1] = green
                        row[offset + 2] = red
                        row[offset + 3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

            let pts = CMTime(value: CMTimeValue(frameIndex), timescale: CMTimeScale(fps))
            guard adaptor.append(pixelBuffer, withPresentationTime: pts) else {
                throw GeneratorError.appendFailed(writer.error?.localizedDescription ?? "append returned false")
            }
        }

        input.markAsFinished()
        await writer.finishWriting()

        guard writer.status == .completed else {
            throw GeneratorError.finishFailed(writer.error?.localizedDescription ?? "status=\(writer.status.rawValue)")
        }

        return try Data(contentsOf: outputURL)
    }
}

@MainActor
@Observable
private final class Phase51ShellHostState {
    var isCommandPalettePresented: Bool = false
    var commandPaletteOpensInNewTab: Bool = false
    var isSettingsPresented: Bool = false
    var isMusicPresented: Bool = false
    var addressFocusRequestID: UUID = UUID()
}

@MainActor
private struct Phase51ShellTestHostView: View {
    let engine: BrowserEngine
    let musicController: MusicController
    @Bindable var hostState: Phase51ShellHostState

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
final class Phase51FloatingVideoIntegrationTests: XCTestCase {
    private static var cachedLandscapeMP4: Data?
    private static var cachedPortraitMP4: Data?

    private var fixtures: FixtureEnvironment!
    private var testWindow: NSWindow?
    private var shellHostingView: NSHostingView<Phase51ShellTestHostView>?
    private var shellHostState: Phase51ShellHostState?
    private var activeEngines: [BrowserEngine] = []
    private var trackedMusicControllers: [MusicController] = []
    private var trackedDatabases: [BrowserDatabase] = []
    private var isolatedPrefStores: [PreferencesStore] = []
    private var disposableSpaceIDs: [UUID] = []
    private var temporaryDirectories: [URL] = []

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try await FixtureEnvironment.resolve()
        try await fixtures.resetAll()

        if Self.cachedLandscapeMP4 == nil {
            Self.cachedLandscapeMP4 = try await SyntheticMP4Generator.generateH264MP4(
                width: 320,
                height: 180,
                durationSeconds: 6,
                fps: 10
            )
        }
        if Self.cachedPortraitMP4 == nil {
            Self.cachedPortraitMP4 = try await SyntheticMP4Generator.generateH264MP4(
                width: 180,
                height: 320,
                durationSeconds: 6,
                fps: 10
            )
        }

        let landscapeData = try XCTUnwrap(Self.cachedLandscapeMP4)
        let portraitData = try XCTUnwrap(Self.cachedPortraitMP4)
        try await registerSyntheticMedia(named: "sample-16x9.mp4", data: landscapeData, on: fixtures.originA)
        try await registerSyntheticMedia(named: "sample-9x16.mp4", data: portraitData, on: fixtures.originA)

        activeEngines = []
        trackedMusicControllers = []
        trackedDatabases = []
        isolatedPrefStores = []
        disposableSpaceIDs = []
        temporaryDirectories = []
    }

    override func tearDown() async throws {
        // Step 1: Detach hosted window views and close test window.
        testWindow?.makeFirstResponder(nil)
        testWindow?.contentView = nil
        testWindow?.close()
        testWindow = nil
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
            engine.dismissFloatingVideo(pauseSource: true)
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

        // Step 5: Explicitly close every tracked BrowserDatabase and remove isolated preferences.
        var databasesToClose = trackedDatabases
        trackedDatabases.removeAll()
        for db in databasesToClose {
            try? await db.closeStorage()
        }
        for prefs in isolatedPrefStores {
            prefs.removeIsolatedSuite()
        }
        isolatedPrefStores.removeAll()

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

    // MARK: - Test 1: YouTube Video Auto-Floats on Tab Switch, Zero Reload, Hover Controls & Seamless Return

    func testYouTubeVideoAutoFloatsOnTabSwitchPreservesSingleWebViewZeroReloadAndRestoresOnReturn() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p51-auto-float")
        let db = try makeTrackedDatabase(at: tempRoot.appendingPathComponent("sequoia.sqlite"))
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let (engine, _, host, window) = makeHostedShell(spaces: spaces, activeSpaceID: spaceID, storage: db)
        await engine.persistSessionNow()

        try await fixtures.originA.resetStats()
        let tab1ID = engine.activeTabID
        let watchURL = fixtures.originA.url(for: "/phase51/youtube-watch?autoplayPreview=1")
        engine.navigate(input: watchURL.absoluteString)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/phase51/youtube-watch")

        let originalWebView = try XCTUnwrap(engine.activeWebView)
        let initialToken = try await evaluateString("window.__loadToken", in: originalWebView)
        try await startPrimaryVideoAndWaitForCandidate(tabID: tab1ID, webView: originalWebView, engine: engine)

        let statsBeforeSwitch = try await fixtures.originA.fetchStats()
        XCTAssertEqual(statsBeforeSwitch.requestCount(forPath: "/phase51/youtube-watch"), 1)
        XCTAssertEqual(engine.registry.loadCount(for: tab1ID), 1)

        // 1. Switch to Tab 2 -> floating player activates automatically using the EXACT same live WKWebView.
        let tab2 = engine.openNewTab(in: .space(spaceID), url: fixtures.originA.url(for: "/page-a"), activate: true)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")

        XCTAssertEqual(engine.activeTabID, tab2.id)
        XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, tab1ID)
        XCTAssertTrue(engine.floatingVideoWebView === originalWebView, "Floating player must reuse the exact same WKWebView")
        XCTAssertEqual(engine.registry.loadCount(for: tab1ID), 1)

        try await waitUntilAsync(timeout: 5.0, description: "floating CSS target & style applied on source video document") {
            let state = try await self.fetchVideoState(in: originalWebView)
            return state.floatingAttr && state.hasFloatingStyle && !state.paused
        }

        let statsAfterSwitch = try await fixtures.originA.fetchStats()
        XCTAssertEqual(statsAfterSwitch.requestCount(forPath: "/phase51/youtube-watch"), 1, "Zero page reload on float activation")

        // 2. Switch across 5 additional tabs in the same Space -> floating stays continuously active with zero flicker.
        var extraTabIDs: [UUID] = []
        for idx in 0..<5 {
            let path = (idx % 2 == 0) ? "/page-b" : "/find-page"
            let extraTab = engine.openNewTab(in: .space(spaceID), url: fixtures.originA.url(for: path), activate: true)
            extraTabIDs.append(extraTab.id)
            await pumpShellLayout(in: host, window: window)
            XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, tab1ID)
            XCTAssertTrue(engine.floatingVideoWebView === originalWebView)
            XCTAssertEqual(engine.floatingVideoSession?.isPlaying, true)
            XCTAssertEqual(engine.registry.loadCount(for: tab1ID), 1)
        }
        _ = extraTabIDs

        // 3. Exercise native hover controls: seek, mute/unmute, pause (keeps player visible!), resume.
        let stateBeforeSeek = try await fetchVideoState(in: originalWebView)
        engine.seekFloatingVideo(by: 0.5)
        try await waitUntilAsync(timeout: 5.0, description: "seekFloatingVideo advances DOM currentTime") {
            let s = try await self.fetchVideoState(in: originalWebView)
            return s.currentTime >= max(0.35, stateBeforeSeek.currentTime + 0.25)
        }

        engine.toggleFloatingVideoMute()
        try await waitUntilAsync(timeout: 5.0, description: "toggleFloatingVideoMute mutes DOM video") {
            let s = try await self.fetchVideoState(in: originalWebView)
            return s.muted
        }

        engine.toggleFloatingVideoMute()
        try await waitUntilAsync(timeout: 5.0, description: "toggleFloatingVideoMute unmutes DOM video") {
            let s = try await self.fetchVideoState(in: originalWebView)
            return !s.muted
        }

        engine.toggleFloatingVideoPlayPause()
        try await waitUntilAsync(timeout: 5.0, description: "toggleFloatingVideoPlayPause pauses while keeping floating visible") {
            let s = try await self.fetchVideoState(in: originalWebView)
            return s.paused && engine.floatingVideoSession?.sourceTabID == tab1ID && engine.floatingVideoSession?.isPlaying == false
        }

        engine.toggleFloatingVideoPlayPause()
        try await waitUntilAsync(timeout: 5.0, description: "toggleFloatingVideoPlayPause resumes DOM video") {
            let s = try await self.fetchVideoState(in: originalWebView)
            return !s.paused && engine.floatingVideoSession?.isPlaying == true
        }

        // 4. Return to source Tab 1 -> floating dismisses cleanly, CSS tags removed, exact same WebView, zero reload.
        engine.returnToFloatingVideoSourceTab()
        await pumpShellLayout(in: host, window: window)

        XCTAssertNil(engine.floatingVideoSession)
        XCTAssertEqual(engine.activeTabID, tab1ID)
        XCTAssertTrue(engine.activeWebView === originalWebView)
        XCTAssertEqual(engine.registry.loadCount(for: tab1ID), 1)

        try await waitUntilAsync(timeout: 5.0, description: "floating DOM attributes & style removed upon return") {
            let s = try await self.fetchVideoState(in: originalWebView)
            return !s.floatingAttr && !s.hasFloatingStyle && !s.paused
        }

        let finalToken = try await evaluateString("window.__loadToken", in: originalWebView)
        XCTAssertEqual(finalToken, initialToken)
        let statsAfterReturn = try await fixtures.originA.fetchStats()
        XCTAssertEqual(statsAfterReturn.requestCount(forPath: "/phase51/youtube-watch"), 1)
    }

    // MARK: - Test 2: Portrait Video Aspect Ratio & Website Scope (.youtubeOnly vs .allSupported)

    func testPortraitVideoAspectRatioAndWebsiteScopeYouTubeOnlyVsAllSupported() async throws {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let (engine, _, host, window) = makeHostedShell(spaces: spaces, activeSpaceID: spaceID)

        // 1. Portrait 9:16 video (180x320) preserves true portrait aspect ratio without stretching.
        let portraitTabID = engine.activeTabID
        engine.navigate(input: fixtures.originA.url(for: "/phase51/youtube-watch?portrait=1").absoluteString)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/phase51/youtube-watch")

        let portraitView = try XCTUnwrap(engine.activeWebView)
        try await startPrimaryVideoAndWaitForCandidate(tabID: portraitTabID, webView: portraitView, engine: engine)
        try await waitUntil(timeout: 5.0, description: "portrait natural dimensions reported in snapshot") {
            guard let snap = engine.webMediaSnapshots[portraitTabID] else { return false }
            return snap.videoWidth == 180 && snap.videoHeight == 320
        }

        let otherTab = engine.openNewTab(in: .space(spaceID), url: fixtures.originA.url(for: "/page-a"), activate: true)
        await pumpShellLayout(in: host, window: window)

        let portraitSession = try XCTUnwrap(engine.floatingVideoSession)
        XCTAssertEqual(portraitSession.sourceTabID, portraitTabID)
        XCTAssertEqual(portraitSession.aspectRatio, 9.0 / 16.0, accuracy: 0.03)

        let viewport = CGSize(width: 1180, height: 760)
        let resolvedPortraitSize = FloatingVideoGeometry.resolvedSize(
            preferredWidth: 320,
            aspectRatio: portraitSession.aspectRatio,
            viewportSize: viewport
        )
        XCTAssertGreaterThan(resolvedPortraitSize.height, resolvedPortraitSize.width, "Portrait video must not stretch to 16:9")
        XCTAssertEqual(
            Double(resolvedPortraitSize.width) / Double(resolvedPortraitSize.height),
            9.0 / 16.0,
            accuracy: 0.03
        )
        XCTAssertLessThanOrEqual(resolvedPortraitSize.height, viewport.height * 0.53)

        // Close portrait tab cleanly before testing generic HTML5 website scope.
        engine.closeTab(id: portraitTabID)
        await pumpShellLayout(in: host, window: window)
        XCTAssertNil(engine.floatingVideoSession)

        // 2. Generic HTML5 video (/phase51/html5-video) does NOT float under default .youtubeOnly scope.
        XCTAssertEqual(engine.settings.floatingVideo.websiteScope, .youtubeOnly)
        let genericTab = engine.openNewTab(
            in: .space(spaceID),
            url: fixtures.originA.url(for: "/phase51/html5-video"),
            activate: true
        )
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/phase51/html5-video")

        let genericView = try XCTUnwrap(engine.activeWebView)
        try await startPrimaryVideoAndWaitForCandidate(tabID: genericTab.id, webView: genericView, engine: engine)

        engine.selectTab(id: otherTab.id)
        await pumpShellLayout(in: host, window: window)
        XCTAssertNil(engine.floatingVideoSession, "Generic HTML5 site must not auto-float under .youtubeOnly scope")

        // 3. Switching scope to .allSupported enables floating for generic HTML5 video.
        engine.updateFloatingVideoSettings { $0.websiteScope = .allSupported }
        engine.selectTab(id: genericTab.id)
        await pumpShellLayout(in: host, window: window)
        try await startPrimaryVideoAndWaitForCandidate(tabID: genericTab.id, webView: genericView, engine: engine)

        engine.selectTab(id: otherTab.id)
        await pumpShellLayout(in: host, window: window)
        XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, genericTab.id)

        // 4. Switching scope back to .youtubeOnly immediately dismisses active generic floating session.
        engine.updateFloatingVideoSettings { $0.websiteScope = .youtubeOnly }
        await pumpShellLayout(in: host, window: window)
        XCTAssertNil(engine.floatingVideoSession, "Reverting scope to .youtubeOnly must dismiss non-YouTube floating session")
    }

    // MARK: - Test 3: Close Pauses & Suppresses Re-Pop Until Return; Closing Source Tab Releases WebView

    func testCloseFloatingVideoPausesSuppressesRePopUntilReturnAndSourceCloseOrNavigationDismisses() async throws {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let (engine, _, host, window) = makeHostedShell(spaces: spaces, activeSpaceID: spaceID)

        let tab1ID = engine.activeTabID
        engine.navigate(input: fixtures.originA.url(for: "/phase51/youtube-watch").absoluteString)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/phase51/youtube-watch")

        let weakSourceRef = captureWeakWebView(for: tab1ID, in: engine)
        try await startPrimaryVideoOnTab(tabID: tab1ID, engine: engine)

        let tab2 = engine.openNewTab(in: .space(spaceID), url: fixtures.originA.url(for: "/page-a"), activate: true)
        await pumpShellLayout(in: host, window: window)
        XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, tab1ID)

        // 1. Close floating player -> pauses source video, keeps source tab open, suppresses re-pop.
        engine.closeFloatingVideoPlayer()
        await pumpShellLayout(in: host, window: window)

        XCTAssertNil(engine.floatingVideoSession)
        XCTAssertNotNil(engine.tabStore.tab(withID: tab1ID), "Closing floating player must leave original tab open")
        try await waitUntilAsync(timeout: 5.0, description: "closeFloatingVideoPlayer pauses DOM video") {
            guard let view = engine.registry.existingWebView(for: tab1ID) else { return false }
            let s = try await self.fetchVideoState(in: view)
            return s.paused && !s.floatingAttr && !s.hasFloatingStyle
        }

        // Switching to another tab and back must NOT re-open floating player while suppressed.
        let tab3 = engine.openNewTab(in: .space(spaceID), url: fixtures.originA.url(for: "/page-b"), activate: true)
        await pumpShellLayout(in: host, window: window)
        XCTAssertNil(engine.floatingVideoSession)
        engine.selectTab(id: tab2.id)
        await pumpShellLayout(in: host, window: window)
        XCTAssertNil(engine.floatingVideoSession)
        _ = tab3

        // 2. Return to Tab 1, resume video, switch away -> floating player activates again.
        engine.selectTab(id: tab1ID)
        await pumpShellLayout(in: host, window: window)
        try await startPrimaryVideoOnTab(tabID: tab1ID, engine: engine)

        engine.selectTab(id: tab2.id)
        await pumpShellLayout(in: host, window: window)
        XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, tab1ID)

        // 3. Close source Tab 1 while floating -> dismisses player and releases WKWebView cleanly (zero leaks).
        autoreleasepool {
            engine.closeTab(id: tab1ID)
        }
        await pumpAndDrainRelease(in: host, window: window)

        XCTAssertNil(engine.floatingVideoSession)
        XCTAssertNil(engine.floatingVideoWebView)
        XCTAssertNil(engine.registry.existingWebView(for: tab1ID))

        try await waitUntilAsync(timeout: 6.0, description: "closed floating source WKWebView deallocates cleanly") {
            await self.pumpAndDrainRelease(in: host, window: window)
            return weakSourceRef.value == nil
        }
    }

    // MARK: - Test 4: Ineligible Videos Never Auto-Float & Space/Private Isolation Strictly Enforced

    func testIneligibleDecorativeMutedAutoplayPausedAndPrivateVideoNeverAutoFloatAndSpaceSwitchDismisses() async throws {
        let testRuntime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let prefs = PreferencesStore(runtime: testRuntime)
        isolatedPrefStores.append(prefs)
        prefs.saveSettings(.default)

        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceAID = spaces[0].id
        let spaceBID = spaces[1].id
        let (engine, _, host, window) = makeHostedShell(spaces: spaces, activeSpaceID: spaceAID)
        engine.onSettingsChanged = { prefs.saveSettings($0) }

        // Allow .allSupported temporarily to prove decorative/muted previews are rejected by eligibility itself.
        engine.updateFloatingVideoSettings { $0.websiteScope = .allSupported }

        // A. Decorative tiny 80x45 & muted autoplay preview without user interaction must NOT auto-float.
        let decorativeTabID = engine.activeTabID
        engine.navigate(input: fixtures.originA.url(for: "/phase51/decorative-preview").absoluteString)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/phase51/decorative-preview")
        if let decView = engine.activeWebView {
            _ = try? await decView.callAsyncJavaScript(
                "return await window.startDecorativeVideos();",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
            await drainMainRunLoop(milliseconds: 120)
        }
        let otherTab = engine.openNewTab(in: .space(spaceAID), url: fixtures.originA.url(for: "/page-a"), activate: true)
        await pumpShellLayout(in: host, window: window)
        XCTAssertNil(engine.floatingVideoSession, "Tiny decorative & muted autoplay previews must never auto-float")
        engine.closeTab(id: decorativeTabID)

        // Restore default .youtubeOnly scope for remaining checks.
        engine.updateFloatingVideoSettings { $0.websiteScope = .youtubeOnly }

        // B. Paused video on /phase51/youtube-watch must NOT auto-float.
        let ytTab = engine.openNewTab(
            in: .space(spaceAID),
            url: fixtures.originA.url(for: "/phase51/youtube-watch"),
            activate: true
        )
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/phase51/youtube-watch")
        let ytView = try XCTUnwrap(engine.activeWebView)
        _ = try await ytView.evaluateJavaScript("window.pausePrimaryVideo()")
        await drainMainRunLoop(milliseconds: 100)

        engine.selectTab(id: otherTab.id)
        await pumpShellLayout(in: host, window: window)
        XCTAssertNil(engine.floatingVideoSession, "Paused video must never auto-float")

        // C. Private tab playing /phase51/youtube-watch must NOT auto-float & zero metadata leaks into PreferencesStore.
        let canaryTitle = "CANARY_PRIVATE_VIDEO_51"
        let privWatchURL = fixtures.originA.url(for: "/phase51/youtube-watch?title=\(canaryTitle)")
        let privTab1 = engine.openNewPrivateTab(url: privWatchURL)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/phase51/youtube-watch")
        let privView = try XCTUnwrap(engine.activeWebView)
        try await startPrimaryVideoAndWaitForCandidate(tabID: privTab1.id, webView: privView, engine: engine)

        _ = engine.openNewPrivateTab(url: fixtures.originA.url(for: "/page-a"))
        await pumpShellLayout(in: host, window: window)
        XCTAssertNil(engine.floatingVideoSession, "Private tab video must never auto-float by default")

        engine.closeActivePrivateSession()
        await drainMainRunLoop(milliseconds: 100)
        if let prefsURL = prefs.fileURL, FileManager.default.fileExists(atPath: prefsURL.path) {
            let prefsBytes = try Data(contentsOf: prefsURL)
            XCTAssertNil(
                prefsBytes.range(of: Data(canaryTitle.utf8)),
                "Private video title must never leak into PreferencesStore"
            )
            XCTAssertNil(
                prefsBytes.range(of: Data("youtube-watch".utf8)),
                "Video URLs must never persist in PreferencesStore"
            )
        }

        // D. Active normal Space A floating video MUST dismiss immediately when switching to Space B.
        engine.selectTab(id: ytTab.id)
        await pumpShellLayout(in: host, window: window)
        try await startPrimaryVideoAndWaitForCandidate(tabID: ytTab.id, webView: ytView, engine: engine)
        engine.selectTab(id: otherTab.id)
        await pumpShellLayout(in: host, window: window)
        XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, ytTab.id)

        engine.selectSpace(id: spaceBID)
        await pumpShellLayout(in: host, window: window)
        XCTAssertNil(engine.floatingVideoSession, "Switching to another Space must immediately dismiss floating video")

        // E. Active normal Space A floating video MUST dismiss immediately when opening a Private tab.
        engine.selectSpace(id: spaceAID)
        engine.selectTab(id: ytTab.id)
        await pumpShellLayout(in: host, window: window)
        try await startPrimaryVideoAndWaitForCandidate(tabID: ytTab.id, webView: ytView, engine: engine)
        engine.selectTab(id: otherTab.id)
        await pumpShellLayout(in: host, window: window)
        XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, ytTab.id)

        _ = engine.openNewPrivateTab(url: fixtures.originA.url(for: "/page-a"))
        await pumpShellLayout(in: host, window: window)
        XCTAssertNil(engine.floatingVideoSession, "Opening a Private tab must immediately dismiss normal-Space floating video")
        engine.closeActivePrivateSession()
    }

    // MARK: - Test 5: YouTube SPA Navigation & All 3 Layout Switches Keep Floating Video Synchronized

    func testYouTubeSPANavigationAndLayoutSwitchesKeepFloatingVideoSynchronized() async throws {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let (engine, _, host, window) = makeHostedShell(spaces: spaces, activeSpaceID: spaceID)

        let tab1ID = engine.activeTabID
        let watchURL = fixtures.originA.url(for: "/phase51/youtube-watch?title=First%20YouTube%20Video")
        engine.navigate(input: watchURL.absoluteString)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/phase51/youtube-watch")

        let originalWebView = try XCTUnwrap(engine.activeWebView)
        let initialToken = try await evaluateString("window.__loadToken", in: originalWebView)
        try await startPrimaryVideoAndWaitForCandidate(tabID: tab1ID, webView: originalWebView, engine: engine)

        _ = engine.openNewTab(in: .space(spaceID), url: fixtures.originA.url(for: "/page-a"), activate: true)
        await pumpShellLayout(in: host, window: window)
        XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, tab1ID)
        XCTAssertEqual(engine.floatingVideoSession?.title, "First YouTube Video")

        // 1. Cycle all 3 layout architectures while floating -> zero reloads, identical WKWebView.
        for arch: TabArchitecture in [.compactTop, .classicTop, .verticalSidebar] {
            engine.setTabArchitecture(arch)
            await pumpShellLayout(in: host, window: window)
            XCTAssertEqual(engine.floatingVideoSession?.sourceTabID, tab1ID)
            XCTAssertTrue(engine.floatingVideoWebView === originalWebView)
            XCTAssertEqual(engine.registry.loadCount(for: tab1ID), 1)
        }

        // 2. Simulate YouTube SPA playlist next-video transition -> title updates cleanly without page reload.
        _ = try await originalWebView.evaluateJavaScript(
            "window.triggerYouTubeSPANavigation('Second YouTube Video', '/media/sample-16x9.mp4')"
        )
        try await waitUntil(timeout: 5.0, description: "floatingVideoSession title updates after yt-navigate-finish") {
            engine.floatingVideoSession?.title == "Second YouTube Video"
        }

        let tokenAfterSPA = try await evaluateString("window.__loadToken", in: originalWebView)
        XCTAssertEqual(tokenAfterSPA, initialToken, "YouTube SPA navigation must not reload the document")
        XCTAssertEqual(engine.registry.loadCount(for: tab1ID), 1)
        XCTAssertTrue(engine.floatingVideoWebView === originalWebView)
    }

    // MARK: - Test 6: 50 Rapid Floating Activation/Dismissal Cycles Leave Zero Leaked WebViews

    func testFiftyFloatingActivationDismissalCyclesLeaveZeroLeakedWebViewsAndLowOverhead() async throws {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let (engine, _, host, window) = makeHostedShell(spaces: spaces, activeSpaceID: spaceID)

        let tab1ID = engine.activeTabID
        engine.navigate(input: fixtures.originA.url(for: "/phase51/youtube-watch").absoluteString)
        await pumpShellLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/phase51/youtube-watch")

        let weakSourceRef = captureWeakWebView(for: tab1ID, in: engine)
        try await startPrimaryVideoOnTab(tabID: tab1ID, engine: engine)

        let tab2 = engine.openNewTab(in: .space(spaceID), url: fixtures.originA.url(for: "/page-a"), activate: false)

        for cycle in 0..<50 {
            if cycle % 10 == 0, let sourceView = engine.registry.existingWebView(for: tab1ID) {
                // Keep playback comfortably away from the 6s loop boundary across rapid cycles.
                _ = try? await sourceView.evaluateJavaScript(
                    "(function () { const v = document.getElementById('primary-video'); if (v && v.currentTime > 3.5) { v.currentTime = 0.2; } return true; })()"
                )
            }

            autoreleasepool {
                engine.selectTab(id: tab2.id)
                host.needsLayout = true
                window.layoutIfNeeded()
                host.layoutSubtreeIfNeeded()
                CATransaction.flush()
            }
            XCTAssertEqual(
                engine.floatingVideoSession?.sourceTabID,
                tab1ID,
                "Floating video should activate on cycle \(cycle)"
            )

            autoreleasepool {
                engine.selectTab(id: tab1ID)
                host.needsLayout = true
                window.layoutIfNeeded()
                host.layoutSubtreeIfNeeded()
                CATransaction.flush()
            }
            XCTAssertNil(
                engine.floatingVideoSession,
                "Floating video should dismiss on return during cycle \(cycle)"
            )
        }

        XCTAssertEqual(engine.registry.loadCount(for: tab1ID), 1, "50 cycles must trigger ZERO reloads")

        // Activate once more, then close source Tab 1 and verify complete WebView deallocation.
        autoreleasepool {
            engine.selectTab(id: tab2.id)
            host.needsLayout = true
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            CATransaction.flush()
            engine.closeTab(id: tab1ID)
        }
        await pumpAndDrainRelease(in: host, window: window)

        XCTAssertNil(engine.floatingVideoSession)
        XCTAssertNil(engine.floatingVideoWebView)

        try await waitUntilAsync(timeout: 6.0, description: "source WKWebView deallocates cleanly after 50 cycles") {
            await self.pumpAndDrainRelease(in: host, window: window)
            return weakSourceRef.value == nil
        }
    }

    // MARK: - Helpers

    private struct VideoDOMState: Sendable {
        let paused: Bool
        let muted: Bool
        let currentTime: Double
        let duration: Double
        let videoWidth: Int
        let videoHeight: Int
        let floatingAttr: Bool
        let hasFloatingStyle: Bool
    }

    private func registerSyntheticMedia(
        named name: String,
        data: Data,
        on origin: FixtureEndpointClient
    ) async throws {
        let endpoint = origin.url(for: "/__register-media/\(name)")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let (_, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        XCTAssertEqual(status, 200, "Failed to register synthetic MP4 '\(name)' on \(origin.baseURL.absoluteString)")
    }

    private func startPrimaryVideoOnTab(tabID: UUID, engine: BrowserEngine) async throws {
        let webView = try XCTUnwrap(engine.registry.existingWebView(for: tabID))
        try await startPrimaryVideoAndWaitForCandidate(tabID: tabID, webView: webView, engine: engine)
    }

    private func startPrimaryVideoAndWaitForCandidate(
        tabID: UUID,
        webView: WKWebView,
        engine: BrowserEngine
    ) async throws {
        let startedRaw = try await webView.callAsyncJavaScript(
            "return await window.startPrimaryVideo();",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        XCTAssertEqual(startedRaw as? Bool, true, "Primary synthetic H.264 video should start playback cleanly")

        try await waitUntil(timeout: 10.0, description: "primary playing video candidate reported to BrowserEngine") {
            guard let snap = engine.webMediaSnapshots[tabID] else { return false }
            return snap.hasVideo
                && snap.isPlaying
                && snap.isPrimaryCandidate
                && !snap.isMuted
                && (snap.duration ?? 0) > 1.0
        }
    }

    private func fetchVideoState(in webView: WKWebView) async throws -> VideoDOMState {
        let raw = try await webView.evaluateJavaScript("window.getVideoState()")
        let dict = try XCTUnwrap(raw as? [String: Any], "Expected dictionary from window.getVideoState()")
        return VideoDOMState(
            paused: (dict["paused"] as? Bool) ?? (dict["paused"] as? NSNumber)?.boolValue ?? true,
            muted: (dict["muted"] as? Bool) ?? (dict["muted"] as? NSNumber)?.boolValue ?? true,
            currentTime: (dict["currentTime"] as? NSNumber)?.doubleValue ?? 0,
            duration: (dict["duration"] as? NSNumber)?.doubleValue ?? 0,
            videoWidth: (dict["videoWidth"] as? NSNumber)?.intValue ?? 0,
            videoHeight: (dict["videoHeight"] as? NSNumber)?.intValue ?? 0,
            floatingAttr: (dict["floatingAttr"] as? Bool) ?? (dict["floatingAttr"] as? NSNumber)?.boolValue ?? false,
            hasFloatingStyle: (dict["hasFloatingStyle"] as? Bool) ?? (dict["hasFloatingStyle"] as? NSNumber)?.boolValue ?? false
        )
    }

    private func captureWeakWebView(for tabID: UUID, in engine: BrowserEngine) -> Phase51WeakRef<WKWebView> {
        autoreleasepool {
            Phase51WeakRef(engine.registry.existingWebView(for: tabID))
        }
    }

    private func makeTrackedDatabase(at url: URL) throws -> BrowserDatabase {
        let db = try BrowserDatabase(databaseURL: url)
        trackedDatabases.append(db)
        return db
    }

    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SequoiaPhase51Tests", isDirectory: true)
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        temporaryDirectories.append(dir)
        return dir
    }

    private func makeHostedShell(
        spaces: [BrowserSpace],
        activeSpaceID: UUID,
        storage: BrowserStorageManaging = NoOpBrowserStorage(),
        settings: BrowserSettings = .default,
        windowSize: NSSize = NSSize(width: 1180, height: 760)
    ) -> (BrowserEngine, MusicController, NSHostingView<Phase51ShellTestHostView>, NSWindow) {
        XCTAssertTrue(
            BrowserSpace.productionSeedIDs.isDisjoint(with: Set(spaces.map(\.id))),
            "Phase 5.1 tests must exclusively use disposable Space UUIDs"
        )
        for space in spaces where !disposableSpaceIDs.contains(space.id) {
            disposableSpaceIDs.append(space.id)
        }

        testWindow?.contentView = nil
        testWindow?.close()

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

        let state = Phase51ShellHostState()
        let host = NSHostingView(
            rootView: Phase51ShellTestHostView(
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

        self.shellHostState = state
        self.shellHostingView = host
        self.testWindow = window

        return (engine, music, host, window)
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

    private func pumpAndDrainRelease(in hostingView: NSView, window: NSWindow) async {
        autoreleasepool {
            window.makeFirstResponder(nil)
            window.recalculateKeyViewLoop()
            hostingView.needsLayout = true
            window.layoutIfNeeded()
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            NSApp.updateWindows()
            CATransaction.flush()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        try? await Task.sleep(for: .milliseconds(30))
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
}
