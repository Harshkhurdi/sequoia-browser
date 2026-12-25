import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import SequoiaBrowser

@MainActor
final class Phase51FloatingVideoUITests: XCTestCase {
    private var createdEngines: [BrowserEngine] = []

    override func tearDown() async throws {
        let engines = createdEngines
        createdEngines.removeAll()
        for engine in engines {
            await engine.registry.removeAllTrackedPersistentStores()
        }
        try await super.tearDown()
    }

    private func makeIsolatedEngine() -> BrowserEngine {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let disposableSpaces = BrowserSpace.makeDisposableTestSeeds()
        for space in disposableSpaces {
            XCTAssertFalse(BrowserSpace.productionSeedIDs.contains(space.id))
        }
        let tabStore = TabStore(spaces: disposableSpaces, activeSpaceID: disposableSpaces[0].id)
        let engine = BrowserEngine(runtime: runtime, tabStore: tabStore)
        createdEngines.append(engine)
        return engine
    }

    private func makeIsolatedWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        return WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 180), configuration: config)
    }

    private func makeSampleSession(
        spaceID: UUID = UUID(),
        title: String = "Sequoia Demo Video",
        isPlaying: Bool = true,
        isMuted: Bool = false,
        volume: Double = 0.8,
        currentTime: Double = 60,
        duration: Double? = 240,
        isLive: Bool = false,
        aspectRatio: Double = 16.0 / 9.0
    ) -> FloatingVideoSession {
        FloatingVideoSession(
            sourceTabID: UUID(),
            identity: .space(spaceID),
            documentGeneration: 1,
            sourceOrigin: "https://www.youtube.com",
            title: title,
            isPlaying: isPlaying,
            isMuted: isMuted,
            volume: volume,
            currentTime: currentTime,
            duration: duration,
            isLive: isLive,
            aspectRatio: aspectRatio
        )
    }

    // MARK: - Canonical Accessibility IDs & Finite vs Live Control States

    func testFloatingVideoAccessibilityIDsAndFiniteVsLiveDescriptors() {
        XCTAssertEqual(FloatingVideoAccessibilityID.container, "sequoia.floatingVideo.container")
        XCTAssertEqual(FloatingVideoAccessibilityID.returnToTab, "sequoia.floatingVideo.returnToTab")
        XCTAssertEqual(FloatingVideoAccessibilityID.systemPiP, "sequoia.floatingVideo.systemPiP")
        XCTAssertEqual(FloatingVideoAccessibilityID.fullscreen, "sequoia.floatingVideo.fullscreen")
        XCTAssertEqual(FloatingVideoAccessibilityID.close, "sequoia.floatingVideo.close")
        XCTAssertEqual(FloatingVideoAccessibilityID.seekBack, "sequoia.floatingVideo.seekBack")
        XCTAssertEqual(FloatingVideoAccessibilityID.playPause, "sequoia.floatingVideo.playPause")
        XCTAssertEqual(FloatingVideoAccessibilityID.seekForward, "sequoia.floatingVideo.seekForward")
        XCTAssertEqual(FloatingVideoAccessibilityID.mute, "sequoia.floatingVideo.mute")
        XCTAssertEqual(FloatingVideoAccessibilityID.volume, "sequoia.floatingVideo.volume")
        XCTAssertEqual(FloatingVideoAccessibilityID.scrubber, "sequoia.floatingVideo.scrubber")
        XCTAssertEqual(FloatingVideoAccessibilityID.liveBadge, "sequoia.floatingVideo.liveBadge")
        XCTAssertEqual(FloatingVideoAccessibilityID.resizeHandle, "sequoia.floatingVideo.resizeHandle")

        // Finite playing video
        let finite = makeSampleSession(currentTime: 60, duration: 240, isLive: false)
        let finiteDesc = FloatingVideoControlDescriptor.resolve(session: finite)
        XCTAssertTrue(finiteDesc.canSeek)
        XCTAssertTrue(finiteDesc.showsScrubber)
        XCTAssertFalse(finiteDesc.showsLiveBadge)
        XCTAssertEqual(finiteDesc.elapsedLabel, "1:00")
        XCTAssertEqual(finiteDesc.remainingLabel, "-3:00")
        XCTAssertEqual(finiteDesc.progressFraction, 0.25, accuracy: 0.001)
        XCTAssertEqual(finiteDesc.playPauseSymbol, "pause.fill")
        XCTAssertEqual(finiteDesc.muteSymbol, "speaker.wave.2.fill")

        // Live stream: MUST hide seek scrubber and display LIVE badge
        let live = makeSampleSession(currentTime: 120, duration: nil, isLive: true)
        let liveDesc = FloatingVideoControlDescriptor.resolve(session: live)
        XCTAssertFalse(liveDesc.canSeek)
        XCTAssertFalse(liveDesc.showsScrubber)
        XCTAssertTrue(liveDesc.showsLiveBadge)
        XCTAssertEqual(liveDesc.remainingLabel, "LIVE")
        XCTAssertEqual(liveDesc.progressFraction, 0)

        // Paused & muted video + blank title fallback
        let pausedMuted = makeSampleSession(title: "   ", isPlaying: false, isMuted: true, volume: 0)
        let pausedDesc = FloatingVideoControlDescriptor.resolve(session: pausedMuted)
        XCTAssertEqual(pausedDesc.title, "Playing Video")
        XCTAssertEqual(pausedDesc.playPauseSymbol, "play.fill")
        XCTAssertEqual(pausedDesc.muteSymbol, "speaker.slash.fill")

        // Inner corner resize grip always faces viewport center
        XCTAssertEqual(FloatingVideoOverlayView.resizeHandleAlignment(for: .bottomRight), .topLeading)
        XCTAssertEqual(FloatingVideoOverlayView.resizeHandleAlignment(for: .bottomLeft), .topTrailing)
        XCTAssertEqual(FloatingVideoOverlayView.resizeHandleAlignment(for: .topRight), .bottomLeading)
        XCTAssertEqual(FloatingVideoOverlayView.resizeHandleAlignment(for: .topLeft), .bottomTrailing)
    }

    // MARK: - A91 Regression: Resize Grip Control Clearance, High Contrast & Visible Controls

    func testA91ResizeGripControlClearanceAcrossAllFourCorners() {
        let bottomRight = FloatingVideoOverlayView.controlBarClearance(for: .bottomRight)
        XCTAssertGreaterThanOrEqual(bottomRight.topLeading, 24)
        XCTAssertEqual(bottomRight.topTrailing, 0)
        XCTAssertEqual(bottomRight.bottomLeading, 0)
        XCTAssertEqual(bottomRight.bottomTrailing, 0)

        let bottomLeft = FloatingVideoOverlayView.controlBarClearance(for: .bottomLeft)
        XCTAssertEqual(bottomLeft.topLeading, 0)
        XCTAssertGreaterThanOrEqual(bottomLeft.topTrailing, 24)
        XCTAssertEqual(bottomLeft.bottomLeading, 0)
        XCTAssertEqual(bottomLeft.bottomTrailing, 0)

        let topRight = FloatingVideoOverlayView.controlBarClearance(for: .topRight)
        XCTAssertEqual(topRight.topLeading, 0)
        XCTAssertEqual(topRight.topTrailing, 0)
        XCTAssertGreaterThanOrEqual(topRight.bottomLeading, 24)
        XCTAssertEqual(topRight.bottomTrailing, 0)

        let topLeft = FloatingVideoOverlayView.controlBarClearance(for: .topLeft)
        XCTAssertEqual(topLeft.topLeading, 0)
        XCTAssertEqual(topLeft.topTrailing, 0)
        XCTAssertEqual(topLeft.bottomLeading, 0)
        XCTAssertGreaterThanOrEqual(topLeft.bottomTrailing, 24)

        // Verify visible controls overlay hosts cleanly across all 4 corners in Light, Dark, and Increased Contrast
        let engine = makeIsolatedEngine()
        let webView = makeIsolatedWebView()
        let session = makeSampleSession(spaceID: engine.activeSpaceID, title: "A91 Clearance Verification")
        let size = CGSize(width: 960, height: 640)

        for corner in FloatingVideoCorner.allCases {
            engine.updateFloatingVideoSettings { $0.preferredCorner = corner }
            for (isDark, highContrast) in [(true, false), (false, false), (true, true), (false, true)] {
                let window = makeOffscreenWindow(
                    rootView: FloatingVideoOverlayView(
                        engine: engine,
                        session: session,
                        webView: webView,
                        isDark: isDark,
                        initialControlsVisible: true
                    ),
                    size: size,
                    isDark: isDark,
                    highContrast: highContrast
                )
                XCTAssertEqual(window.contentView?.bounds.width ?? 0, size.width, accuracy: 1.0)
                XCTAssertEqual(window.contentView?.bounds.height ?? 0, size.height, accuracy: 1.0)
                XCTAssertFalse(window.firstResponder === webView)
                tearDownWindow(window)
            }
        }
    }

    // MARK: - Aspect Ratio Geometry (9:16, 1:1, 16:9, 21:9) & Viewport Clamping

    func testFloatingVideoAspectRatioGeometryAndViewportClamping() {
        let standardViewport = CGSize(width: 1180, height: 760)
        let narrowViewport = CGSize(width: 680, height: 500)

        // Default 16:9 -> 320 x 180
        let standard16x9 = FloatingVideoGeometry.resolvedSize(
            preferredWidth: 320,
            aspectRatio: 16.0 / 9.0,
            viewportSize: standardViewport
        )
        XCTAssertEqual(standard16x9.width, 320, accuracy: 1.0)
        XCTAssertEqual(standard16x9.height, 180, accuracy: 1.0)

        // Portrait 9:16 preserves aspect ratio and stays within vertical cap
        let portraitRatio = 9.0 / 16.0
        let portrait = FloatingVideoGeometry.resolvedSize(
            preferredWidth: 320,
            aspectRatio: portraitRatio,
            viewportSize: narrowViewport
        )
        XCTAssertLessThanOrEqual(portrait.height, narrowViewport.height * 0.52 + 1.0)
        XCTAssertEqual(portrait.width / portrait.height, portraitRatio, accuracy: 0.03)

        // Square 1:1
        let square = FloatingVideoGeometry.resolvedSize(
            preferredWidth: 280,
            aspectRatio: 1.0,
            viewportSize: standardViewport
        )
        XCTAssertEqual(square.width, square.height, accuracy: 1.0)

        // Ultrawide 21:9
        let ultrawideRatio = 21.0 / 9.0
        let ultrawide = FloatingVideoGeometry.resolvedSize(
            preferredWidth: 420,
            aspectRatio: ultrawideRatio,
            viewportSize: standardViewport
        )
        XCTAssertEqual(ultrawide.width / ultrawide.height, ultrawideRatio, accuracy: 0.03)

        // Clamping never allows offscreen origins
        let clampedNeg = FloatingVideoGeometry.clampedOrigin(
            CGPoint(x: -500, y: -500),
            playerSize: standard16x9,
            viewportSize: narrowViewport
        )
        XCTAssertGreaterThanOrEqual(clampedNeg.x, FloatingVideoSettings.edgeInsetPt)
        XCTAssertGreaterThanOrEqual(clampedNeg.y, FloatingVideoSettings.edgeInsetPt)

        let clampedFar = FloatingVideoGeometry.clampedOrigin(
            CGPoint(x: 5000, y: 5000),
            playerSize: standard16x9,
            viewportSize: narrowViewport
        )
        XCTAssertLessThanOrEqual(clampedFar.x + standard16x9.width, narrowViewport.width - FloatingVideoSettings.edgeInsetPt + 1.0)
        XCTAssertLessThanOrEqual(clampedFar.y + standard16x9.height, narrowViewport.height - FloatingVideoSettings.edgeInsetPt + 1.0)
    }

    // MARK: - FloatingVideoOverlayView Hosting Across Palettes, Corners, Themes & Window Sizes

    func testFloatingVideoOverlayRendersAcrossPalettesCornersThemesAndSizes() {
        let engine = makeIsolatedEngine()
        let webView = makeIsolatedWebView()

        let sessions: [FloatingVideoSession] = [
            makeSampleSession(spaceID: engine.activeSpaceID, title: "16:9 Video", duration: 300, isLive: false, aspectRatio: 16.0 / 9.0),
            makeSampleSession(spaceID: engine.activeSpaceID, title: "Live Broadcast", duration: nil, isLive: true, aspectRatio: 16.0 / 9.0),
            makeSampleSession(spaceID: engine.activeSpaceID, title: "Portrait Short", duration: 45, isLive: false, aspectRatio: 9.0 / 16.0),
            makeSampleSession(spaceID: engine.activeSpaceID, title: "Ultrawide Trailer", duration: 150, isLive: false, aspectRatio: 21.0 / 9.0),
        ]

        // All 5 palettes in Dark & Light modes
        for isDark in [true, false] {
            for palette in PaletteID.allCases {
                engine.updateSettings {
                    $0.theme = isDark ? .dark : .light
                    $0.paletteID = palette
                }
                let size = CGSize(width: 1180, height: 760)
                let window = makeOffscreenWindow(
                    rootView: FloatingVideoOverlayView(
                        engine: engine,
                        session: sessions[0],
                        webView: webView,
                        isDark: isDark
                    ),
                    size: size,
                    isDark: isDark
                )
                XCTAssertEqual(window.contentView?.bounds.width ?? 0, size.width, accuracy: 1.0)
                XCTAssertEqual(window.contentView?.bounds.height ?? 0, size.height, accuracy: 1.0)
                tearDownWindow(window)
            }
        }

        // All 4 corners + finite/live/portrait/ultrawide + narrow 680x500 window
        for (index, corner) in FloatingVideoCorner.allCases.enumerated() {
            engine.updateFloatingVideoSettings { $0.preferredCorner = corner }
            let session = sessions[index % sessions.count]
            for size in [CGSize(width: 680, height: 500), CGSize(width: 1180, height: 760)] {
                let window = makeOffscreenWindow(
                    rootView: FloatingVideoOverlayView(
                        engine: engine,
                        session: session,
                        webView: webView,
                        isDark: index.isMultiple(of: 2)
                    ),
                    size: size,
                    isDark: index.isMultiple(of: 2)
                )
                XCTAssertEqual(window.contentView?.bounds.width ?? 0, size.width, accuracy: 1.0)
                XCTAssertEqual(window.contentView?.bounds.height ?? 0, size.height, accuracy: 1.0)
                tearDownWindow(window)
            }
        }
    }

    // MARK: - Video Playback Settings Section & Preferences Reset

    func testBrowserSettingsSheetViewVideoPlaybackSectionAndPreferences() {
        let engine = makeIsolatedEngine()

        // Default values
        XCTAssertTrue(engine.settings.floatingVideo.autoShowOnTabSwitch)
        XCTAssertEqual(engine.settings.floatingVideo.websiteScope, .youtubeOnly)
        XCTAssertTrue(engine.settings.floatingVideo.rememberSizeAndPosition)
        XCTAssertTrue(engine.settings.floatingVideo.pauseOnClose)
        XCTAssertEqual(engine.settings.floatingVideo.preferredCorner, .bottomRight)
        XCTAssertEqual(engine.settings.floatingVideo.preferredWidthPt, 320, accuracy: 0.5)

        // Mutate preferences and verify Reset restores corner & width without altering scope/toggles
        engine.updateFloatingVideoSettings {
            $0.websiteScope = .allSupported
            $0.pauseOnClose = false
            $0.preferredCorner = .topLeft
            $0.preferredWidthPt = 440
        }
        XCTAssertEqual(engine.settings.floatingVideo.websiteScope, .allSupported)
        XCTAssertEqual(engine.settings.floatingVideo.preferredCorner, .topLeft)
        XCTAssertEqual(engine.settings.floatingVideo.preferredWidthPt, 440, accuracy: 0.5)

        engine.resetFloatingVideoPositionAndSize()
        XCTAssertEqual(engine.settings.floatingVideo.preferredCorner, .bottomRight)
        XCTAssertEqual(engine.settings.floatingVideo.preferredWidthPt, 320, accuracy: 0.5)
        XCTAssertEqual(engine.settings.floatingVideo.websiteScope, .allSupported)

        let size = CGSize(width: 500, height: 700)
        for isDark in [true, false] {
            let window = makeOffscreenWindow(
                rootView: BrowserSettingsSheetView(engine: engine, isDark: isDark, onDismiss: {}),
                size: size,
                isDark: isDark
            )
            XCTAssertEqual(window.contentView?.bounds.width ?? 0, size.width, accuracy: 1.0)
            XCTAssertEqual(window.contentView?.bounds.height ?? 0, size.height, accuracy: 1.0)
            tearDownWindow(window)
        }
    }

    // MARK: - BrowserShellView Across All 3 Chrome Layouts & Zero Focus Theft

    func testBrowserShellWithFloatingVideoOverlayAcrossAllLayoutsPreservesFocus() {
        let engine = makeIsolatedEngine()
        let floatingWebView = makeIsolatedWebView()
        let session = makeSampleSession(spaceID: engine.activeSpaceID)

        let layouts: [(TabArchitecture, Bool)] = [
            (.verticalSidebar, false),
            (.verticalSidebar, true),
            (.compactTop, false),
            (.classicTop, false),
        ]

        for (architecture, collapsed) in layouts {
            engine.updateSettings {
                $0.tabArchitecture = architecture
                $0.sidebarCollapsed = collapsed
            }
            for isDark in [true, false] {
                engine.updateSettings { $0.theme = isDark ? .dark : .light }
                let size = CGSize(width: 1180, height: 760)
                let window = makeOffscreenWindow(
                    rootView: Phase51ShellWithOverlayHarness(
                        engine: engine,
                        session: session,
                        floatingWebView: floatingWebView,
                        isDark: isDark
                    ),
                    size: size,
                    isDark: isDark
                )
                XCTAssertEqual(window.contentView?.bounds.width ?? 0, size.width, accuracy: 1.0)
                XCTAssertEqual(window.contentView?.bounds.height ?? 0, size.height, accuracy: 1.0)
                // Attaching the floating WebView with preserveFocusOnAttach == false must never hijack focus to it
                XCTAssertFalse(
                    window.firstResponder === floatingWebView,
                    "Floating video WebView must not steal first responder on attach"
                )
                tearDownWindow(window)
            }
        }
    }

    // MARK: - Offscreen Window Helpers (`isReleasedWhenClosed = false`)

    private func makeOffscreenWindow<V: View>(
        rootView: V,
        size: CGSize,
        isDark: Bool,
        highContrast: Bool = false
    ) -> NSWindow {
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
        let appearanceName: NSAppearance.Name
        if highContrast {
            appearanceName = isDark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua
        } else {
            appearanceName = isDark ? .darkAqua : .aqua
        }
        window.appearance = NSAppearance(named: appearanceName)
        window.backgroundColor = NSColor(hex: isDark ? "#141519" : "#F7F8FA")
        window.contentView = hostingView
        window.setFrame(NSRect(x: -4000, y: -4000, width: size.width, height: size.height), display: true)
        window.displayIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
        return window
    }

    private func tearDownWindow(_ window: NSWindow) {
        window.makeFirstResponder(nil)
        window.contentView = nil
        window.orderOut(nil)
        window.close()
    }
}

@MainActor
private struct Phase51ShellWithOverlayHarness: View {
    let engine: BrowserEngine
    let session: FloatingVideoSession
    let floatingWebView: WKWebView
    let isDark: Bool
    @State private var commandOpen = false
    @State private var commandInNewTab = false
    @State private var settingsOpen = false

    var body: some View {
        BrowserShellView(
            engine: engine,
            isCommandPalettePresented: $commandOpen,
            commandPaletteOpensInNewTab: $commandInNewTab,
            isSettingsPresented: $settingsOpen,
            addressFocusRequestID: UUID()
        ) {
            FloatingVideoOverlayView(
                engine: engine,
                session: session,
                webView: floatingWebView,
                isDark: isDark
            )
        }
    }
}
