import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import SequoiaBrowser

@MainActor
final class Phase5MusicChromeIntegrationUITests: XCTestCase {
    private var createdEngines: [BrowserEngine] = []

    override func tearDown() async throws {
        let engines = createdEngines
        createdEngines.removeAll()
        for engine in engines {
            await engine.registry.removeAllTrackedPersistentStores()
        }
        try await super.tearDown()
    }

    private func makeIsolatedEnvironment() -> (RuntimeEnvironment, BrowserEngine, MusicController) {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let disposableSpaces = BrowserSpace.makeDisposableTestSeeds()
        for space in disposableSpaces {
            XCTAssertFalse(BrowserSpace.productionSeedIDs.contains(space.id))
        }
        let tabStore = TabStore(spaces: disposableSpaces, activeSpaceID: disposableSpaces[0].id)
        let engine = BrowserEngine(runtime: runtime, tabStore: tabStore)
        createdEngines.append(engine)
        let music = MusicController(runtime: runtime, enableSystemNowPlaying: false)
        return (runtime, engine, music)
    }

    // MARK: - BrowserShellView With Live MusicController Across All 3 Layouts, Themes & Popover States

    func testBrowserShellWithMusicControllerAcrossAllLayoutsThemesAndPopoverStates() {
        let (_, engine, music) = makeIsolatedEnvironment()

        struct LayoutScenario {
            let architecture: TabArchitecture
            let sidebarCollapsed: Bool
        }

        let scenarios: [LayoutScenario] = [
            LayoutScenario(architecture: .verticalSidebar, sidebarCollapsed: false),
            LayoutScenario(architecture: .verticalSidebar, sidebarCollapsed: true),
            LayoutScenario(architecture: .compactTop, sidebarCollapsed: false),
            LayoutScenario(architecture: .classicTop, sidebarCollapsed: false),
        ]
        let sizes: [CGSize] = [
            CGSize(width: 1180, height: 760),
            CGSize(width: 680, height: 520),
        ]

        for scenario in scenarios {
            engine.updateSettings { settings in
                settings.tabArchitecture = scenario.architecture
                settings.sidebarCollapsed = scenario.sidebarCollapsed
            }
            for theme in [ThemePreference.dark, ThemePreference.light] {
                engine.updateSettings { $0.theme = theme }
                for musicOpen in [false, true] {
                    for size in sizes {
                        let harness = Phase5ShellHarness(
                            engine: engine,
                            musicController: music,
                            musicOpen: musicOpen
                        )
                        let window = makeOffscreenWindow(
                            rootView: harness,
                            size: size,
                            isDark: theme == .dark
                        )
                        XCTAssertEqual(window.contentView?.bounds.width ?? 0, size.width, accuracy: 1.0)
                        XCTAssertEqual(window.contentView?.bounds.height ?? 0, size.height, accuracy: 1.0)
                        tearDownWindow(window)
                    }
                }
            }
        }
    }

    // MARK: - Zero-Reload Layout Switching Invariant While Music Popover Is Open

    func testLayoutSwitchingWhileMusicPopoverIsOpenPreservesActiveTabAndWebViewIdentity() {
        let (_, engine, music) = makeIsolatedEnvironment()
        let testURL = URL(string: "http://127.0.0.1:1/phase5-zero-reload")!

        let openedTab = engine.openNewTab(
            url: testURL,
            title: "Zero Reload Test",
            activate: true
        )
        let initialTabID = openedTab.id
        let initialWebView = engine.activeWebView
        XCTAssertNotNil(initialWebView, "Expected live WKWebView attached for opened tab")

        let size = CGSize(width: 1180, height: 760)
        let harness = Phase5ShellHarness(
            engine: engine,
            musicController: music,
            musicOpen: true
        )
        let window = makeOffscreenWindow(rootView: harness, size: size, isDark: true)

        let transitions: [(TabArchitecture, Bool)] = [
            (.verticalSidebar, false),
            (.verticalSidebar, true),
            (.compactTop, false),
            (.classicTop, false),
            (.verticalSidebar, false),
        ]

        for (architecture, collapsed) in transitions {
            engine.updateSettings { settings in
                settings.tabArchitecture = architecture
                settings.sidebarCollapsed = collapsed
            }
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

            XCTAssertEqual(engine.activeTabID, initialTabID)
            XCTAssertEqual(engine.activeTab.url, testURL)
            XCTAssertTrue(
                engine.activeWebView === initialWebView,
                "WKWebView must stay attached without recreation when switching to \(architecture.rawValue) (collapsed=\(collapsed)) while Music popover is open"
            )
        }

        tearDownWindow(window)
    }

    // MARK: - Command Palette Music Player Action Metadata & Hosting

    func testCommandPaletteMusicActionMetadataAndPresentation() {
        let (_, engine, _) = makeIsolatedEnvironment()

        let musicItem = CommandPaletteItem(
            id: "action-toggle-music",
            kind: .action,
            title: "Toggle Music Player",
            subtitle: "Open frosted ambient & tab media player",
            actionID: .toggleMusicPlayer,
            score: 100
        )
        let settingsItem = CommandPaletteItem(
            id: "action-open-settings",
            kind: .action,
            title: "Open Settings",
            subtitle: "Tabs, layout & appearance",
            actionID: .openSettings,
            score: 90
        )

        XCTAssertEqual(CommandPaletteView.actionIconName(for: .toggleMusicPlayer), "music.note")
        XCTAssertEqual(CommandPaletteView.actionIconName(for: .openSettings), "slider.horizontal.3")
        // Command-M stays reserved for Minimize; Shift-Command-M is shown for Music Player.
        XCTAssertEqual(CommandPaletteView.shortcutBadgeText(for: musicItem), "⇧⌘M")
        XCTAssertNil(CommandPaletteView.shortcutBadgeText(for: settingsItem))

        let size = CGSize(width: 720, height: 520)
        for isDark in [true, false] {
            let window = makeOffscreenWindow(
                rootView: CommandPaletteView(
                    engine: engine,
                    isDark: isDark,
                    openInNewTab: false,
                    onDismiss: {},
                    onOpenSettings: {},
                    onNewTab: {},
                    onToggleMusic: {}
                ),
                size: size,
                isDark: isDark
            )
            XCTAssertEqual(window.contentView?.bounds.width ?? 0, size.width, accuracy: 1.0)
            XCTAssertEqual(window.contentView?.bounds.height ?? 0, size.height, accuracy: 1.0)
            tearDownWindow(window)
        }
    }

    // MARK: - Chrome Views Backward Compatibility (With & Without MusicController)

    func testChromeViewsRenderCleanlyWithAndWithoutMusicController() {
        let (_, engine, music) = makeIsolatedEnvironment()
        let focusID = UUID()

        for isDark in [true, false] {
            for optionalMusic: MusicController? in [nil, music] {
                let openMusic: (() -> Void)? = optionalMusic != nil ? {} : nil

                // Expanded vertical sidebar
                engine.updateSettings {
                    $0.tabArchitecture = .verticalSidebar
                    $0.sidebarCollapsed = false
                }
                let sidebarWindow = makeOffscreenWindow(
                    rootView: VerticalSidebarChromeView(
                        engine: engine,
                        isDark: isDark,
                        focusRequestID: focusID,
                        onNewTab: {},
                        onOpenCommandBar: {},
                        onOpenSettings: {},
                        musicController: optionalMusic,
                        onOpenMusic: openMusic
                    ),
                    size: CGSize(width: SequoiaLayoutMetrics.sidebarExpandedWidth, height: 680),
                    isDark: isDark
                )
                XCTAssertEqual(
                    sidebarWindow.contentView?.bounds.width ?? 0,
                    SequoiaLayoutMetrics.sidebarExpandedWidth,
                    accuracy: 1.0
                )
                tearDownWindow(sidebarWindow)

                // Collapsed vertical sidebar top bar
                engine.updateSettings { $0.sidebarCollapsed = true }
                let collapsedWindow = makeOffscreenWindow(
                    rootView: VerticalSidebarChromeView(
                        engine: engine,
                        isDark: isDark,
                        focusRequestID: focusID,
                        onNewTab: {},
                        onOpenCommandBar: {},
                        onOpenSettings: {},
                        musicController: optionalMusic,
                        onOpenMusic: openMusic
                    ),
                    size: CGSize(width: 1080, height: SequoiaLayoutMetrics.sidebarCollapsedBarHeight),
                    isDark: isDark
                )
                XCTAssertEqual(collapsedWindow.contentView?.bounds.width ?? 0, 1080, accuracy: 1.0)
                tearDownWindow(collapsedWindow)

                // Compact top chrome
                let compactWindow = makeOffscreenWindow(
                    rootView: CompactTopChromeView(
                        engine: engine,
                        isDark: isDark,
                        focusRequestID: focusID,
                        availableWidth: 1080,
                        onNewTab: {},
                        onOpenCommandBar: {},
                        onOpenSettings: {},
                        musicController: optionalMusic,
                        onOpenMusic: openMusic
                    ),
                    size: CGSize(width: 1080, height: SequoiaLayoutMetrics.compactTopBarHeight),
                    isDark: isDark
                )
                XCTAssertEqual(compactWindow.contentView?.bounds.width ?? 0, 1080, accuracy: 1.0)
                tearDownWindow(compactWindow)

                // Classic top chrome
                let classicWindow = makeOffscreenWindow(
                    rootView: ClassicTopChromeView(
                        engine: engine,
                        isDark: isDark,
                        focusRequestID: focusID,
                        availableWidth: 1080,
                        onNewTab: {},
                        onOpenCommandBar: {},
                        onOpenSettings: {},
                        musicController: optionalMusic,
                        onOpenMusic: openMusic
                    ),
                    size: CGSize(width: 1080, height: SequoiaLayoutMetrics.classicTopTotalHeight),
                    isDark: isDark
                )
                XCTAssertEqual(classicWindow.contentView?.bounds.width ?? 0, 1080, accuracy: 1.0)
                tearDownWindow(classicWindow)
            }
        }
    }

    // MARK: - Offscreen NSWindow Helpers (`isReleasedWhenClosed = false`)

    private func makeOffscreenWindow<V: View>(rootView: V, size: CGSize, isDark: Bool) -> NSWindow {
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
        window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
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
private struct Phase5ShellHarness: View {
    let engine: BrowserEngine
    let musicController: MusicController
    @State private var commandOpen = false
    @State private var commandInNewTab = false
    @State private var settingsOpen = false
    @State private var musicOpen: Bool

    init(
        engine: BrowserEngine,
        musicController: MusicController,
        musicOpen: Bool
    ) {
        self.engine = engine
        self.musicController = musicController
        self._musicOpen = State(initialValue: musicOpen)
    }

    var body: some View {
        BrowserShellView(
            engine: engine,
            isCommandPalettePresented: $commandOpen,
            commandPaletteOpensInNewTab: $commandInNewTab,
            isSettingsPresented: $settingsOpen,
            musicController: musicController,
            isMusicPresented: $musicOpen,
            addressFocusRequestID: UUID()
        )
    }
}
