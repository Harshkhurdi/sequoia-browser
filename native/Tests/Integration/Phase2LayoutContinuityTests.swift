import AppKit
import Foundation
import Observation
import SwiftUI
import WebKit
import XCTest
@testable import SequoiaBrowser

@MainActor
@Observable
private final class Phase2ShellHostState {
    var isCommandPalettePresented: Bool = false
    var commandPaletteOpensInNewTab: Bool = false
    var isSettingsPresented: Bool = false
    var addressFocusRequestID: UUID = UUID()
}

@MainActor
private struct Phase2ShellTestHostView: View {
    let engine: BrowserEngine
    @Bindable var hostState: Phase2ShellHostState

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
final class Phase2LayoutContinuityTests: XCTestCase {
    private var fixtures: FixtureEnvironment!
    private var testWindow: NSWindow?
    private var hostingView: NSHostingView<Phase2ShellTestHostView>?
    private var hostState: Phase2ShellHostState?
    private var activeEngine: BrowserEngine?
    private var disposableSpaceIDs: [UUID] = []

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try await FixtureEnvironment.resolve()
        try await fixtures.resetAll()
        disposableSpaceIDs = []
    }

    override func tearDown() async throws {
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
        hostingView = nil
        hostState = nil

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

    // MARK: - Test 1: Full Layout Switch Continuity in Dark & Light Themes

    func testLiveLayoutSwitchSideCompactClassicSidePreservesIdentityFormScrollAndZeroReloadsInBothThemes() async throws {
        let initialSettings = BrowserSettings(
            theme: .dark,
            tabArchitecture: .verticalSidebar,
            preferredTopLayout: .compactTop,
            sidebarCollapsed: false
        )
        let (engine, _, host, window) = makeHostedShell(settings: initialSettings)
        let tabID = engine.activeTabID

        // Load Origin A /page-a in the live BrowserShellView.
        engine.navigate(input: fixtures.originA.url(for: "/page-a").absoluteString)
        await pumpLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")
        await pumpLayout(in: host, window: window)

        let initialWebView = try XCTUnwrap(engine.activeWebView)
        let initialIdentity = ObjectIdentifier(initialWebView)
        let initialLoadID = try await evaluateString("document.getElementById('load-id').textContent", in: initialWebView)
        let initialTitle = engine.activeTab.title
        let initialURL = try XCTUnwrap(engine.activeTab.url)

        let initialStats = try await fixtures.originA.fetchStats()
        XCTAssertEqual(initialStats.requestCount(forPath: "/page-a"), 1)
        XCTAssertEqual(engine.registry.loadCount(for: tabID), 1)
        XCTAssertEqual(initialTitle, "Fixture Page A")

        // Mutate unsaved form input and scroll to y = 600.
        let expectedDraft = "sequoia-unsaved-form-state-42"
        _ = try await initialWebView.evaluateJavaScript(
            """
            (function () {
              const input = document.getElementById('draft-field');
              input.value = '\(expectedDraft)';
              window.scrollTo(0, 600);
              return true;
            })();
            """
        )
        await pumpLayout(in: host, window: window)
        try await waitUntilAsync(timeout: 5.0, description: "initial scrollY reaches >= 500") {
            let y = try await self.evaluateDouble("window.scrollY", in: initialWebView)
            return y >= 500
        }

        // Helper to assert every continuity invariant after each transition.
        func verifyInvariants(stepLabel: String) async throws {
            let currentWebView = try XCTUnwrap(engine.activeWebView, "Missing activeWebView at \(stepLabel)")
            XCTAssertEqual(
                ObjectIdentifier(currentWebView),
                initialIdentity,
                "WKWebView object identity changed at \(stepLabel)"
            )
            XCTAssertNotNil(
                currentWebView.superview,
                "WKWebView detached from BrowserShellView hierarchy at \(stepLabel)"
            )

            let domLoadID = try await evaluateString(
                "document.getElementById('load-id').textContent",
                in: currentWebView
            )
            let draftValue = try await evaluateString(
                "document.getElementById('draft-field').value",
                in: currentWebView
            )
            let scrollY = try await evaluateDouble("window.scrollY", in: currentWebView)
            let stats = try await fixtures.originA.fetchStats()

            XCTAssertEqual(domLoadID, initialLoadID, "DOM #load-id changed (unexpected reload) at \(stepLabel)")
            XCTAssertEqual(
                stats.requestCount(forPath: "/page-a"),
                1,
                "Server received extra HTTP request for /page-a at \(stepLabel)"
            )
            XCTAssertEqual(
                engine.registry.loadCount(for: tabID),
                1,
                "WebViewRegistry recorded extra committed load at \(stepLabel)"
            )
            XCTAssertEqual(engine.activeTabID, tabID, "Selected tab changed at \(stepLabel)")
            XCTAssertEqual(engine.activeTab.url, initialURL, "Tab URL changed at \(stepLabel)")
            XCTAssertEqual(engine.activeTab.title, initialTitle, "Tab title changed at \(stepLabel)")
            XCTAssertEqual(draftValue, expectedDraft, "Unsaved form draft lost at \(stepLabel)")
            XCTAssertGreaterThanOrEqual(scrollY, 500, "Scroll offset lost at \(stepLabel)")
        }

        // Dark mode transitions:
        // Side (expanded) -> Compact Top -> Classic Top -> Side (expanded) -> Collapsed Sidebar -> Side (expanded)
        let darkSteps: [(String, @MainActor () -> Void)] = [
            ("Dark: Compact Top", {
                engine.setTabArchitecture(.compactTop)
                XCTAssertEqual(engine.settings.tabArchitecture, .compactTop)
            }),
            ("Dark: Classic Top", {
                engine.setTabArchitecture(.classicTop)
                XCTAssertEqual(engine.settings.tabArchitecture, .classicTop)
            }),
            ("Dark: Side Expanded", {
                engine.setTabArchitecture(.verticalSidebar)
                XCTAssertEqual(engine.settings.tabArchitecture, .verticalSidebar)
                XCTAssertFalse(engine.settings.sidebarCollapsed)
            }),
            ("Dark: Collapsed Sidebar", {
                engine.toggleSidebarCollapsed()
                XCTAssertEqual(engine.settings.tabArchitecture, .verticalSidebar)
                XCTAssertTrue(engine.settings.sidebarCollapsed)
            }),
            ("Dark: Side Expanded After Collapse", {
                engine.toggleSidebarCollapsed()
                XCTAssertEqual(engine.settings.tabArchitecture, .verticalSidebar)
                XCTAssertFalse(engine.settings.sidebarCollapsed)
            }),
        ]

        for (label, action) in darkSteps {
            action()
            await pumpLayout(in: host, window: window)
            try await verifyInvariants(stepLabel: label)
        }

        // Switch to Light mode and repeat Side -> Compact Top -> Classic Top -> Side.
        engine.toggleTheme()
        XCTAssertEqual(engine.settings.theme, .light)
        await pumpLayout(in: host, window: window)
        try await verifyInvariants(stepLabel: "Light: Side Expanded")

        let lightSteps: [(String, @MainActor () -> Void)] = [
            ("Light: Compact Top", {
                engine.setTabArchitecture(.compactTop)
                XCTAssertEqual(engine.settings.tabArchitecture, .compactTop)
            }),
            ("Light: Classic Top", {
                engine.setTabArchitecture(.classicTop)
                XCTAssertEqual(engine.settings.tabArchitecture, .classicTop)
            }),
            ("Light: Side Expanded", {
                engine.setTabArchitecture(.verticalSidebar)
                XCTAssertEqual(engine.settings.tabArchitecture, .verticalSidebar)
                XCTAssertFalse(engine.settings.sidebarCollapsed)
            }),
        ]

        for (label, action) in lightSteps {
            action()
            await pumpLayout(in: host, window: window)
            try await verifyInvariants(stepLabel: label)
        }
    }

    // MARK: - Test 2: 20-Cycle Layout Switch Latency Benchmark (< 150ms Target)

    func testTwentyCycleLayoutSwitchLatencyUnderTarget() async throws {
        let initialSettings = BrowserSettings(
            theme: .dark,
            tabArchitecture: .verticalSidebar,
            preferredTopLayout: .compactTop,
            sidebarCollapsed: false
        )
        let (engine, _, host, window) = makeHostedShell(settings: initialSettings)
        let tabID = engine.activeTabID

        engine.navigate(input: fixtures.originA.url(for: "/page-a").absoluteString)
        await pumpLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")
        await pumpLayout(in: host, window: window)

        let webView = try XCTUnwrap(engine.activeWebView)
        let initialIdentity = ObjectIdentifier(webView)
        let initialLoadID = try await evaluateString("document.getElementById('load-id').textContent", in: webView)

        let cycleTargets: [TabArchitecture] = [.compactTop, .classicTop, .verticalSidebar]

        // 1 warm-up cycle (excluded from sample statistics per PERFORMANCE.md).
        for target in cycleTargets {
            engine.setTabArchitecture(target)
            settleLayoutSynchronously(in: host, window: window)
        }

        // Measure 20 full cycles (Side -> Compact -> Classic -> Side = 60 transitions).
        let clock = ContinuousClock()
        var transitionDurationsMs: [Double] = []
        transitionDurationsMs.reserveCapacity(60)

        for _ in 0..<20 {
            for target in cycleTargets {
                let start = clock.now
                engine.setTabArchitecture(target)
                settleLayoutSynchronously(in: host, window: window)
                let duration = start.duration(to: clock.now)
                let ms = Self.durationMilliseconds(duration)
                transitionDurationsMs.append(ms)
            }
        }

        let sorted = transitionDurationsMs.sorted()
        let medianMs = Self.percentile(0.50, sortedValues: sorted)
        let p95Ms = Self.percentile(0.95, sortedValues: sorted)

        print(
            String(
                format: "[PERF] Layout switch 20-cycle median=%.2fms p95=%.2fms (samples=%d warmUp=1)",
                medianMs,
                p95Ms,
                sorted.count
            )
        )

        // Verify zero reloads and intact view identity after all 20 cycles.
        let finalWebView = try XCTUnwrap(engine.activeWebView)
        let finalLoadID = try await evaluateString("document.getElementById('load-id').textContent", in: finalWebView)
        let stats = try await fixtures.originA.fetchStats()

        XCTAssertEqual(ObjectIdentifier(finalWebView), initialIdentity)
        XCTAssertEqual(finalLoadID, initialLoadID)
        XCTAssertEqual(stats.requestCount(forPath: "/page-a"), 1, "20 layout cycles must trigger zero reloads")
        XCTAssertEqual(engine.registry.loadCount(for: tabID), 1)
        XCTAssertLessThan(
            medianMs,
            150.0,
            "Layout switch median latency (\(String(format: "%.2f", medianMs))ms) exceeded 150ms target"
        )
    }

    // MARK: - Test 3: Command Palette End-to-End Precedence, Deduplication, Space Isolation & New Tab Mode

    func testCommandPaletteEndToEndSelectionDeduplicationAndNewTabMode() async throws {
        let space1ID = UUID()
        let space2ID = UUID()
        let (engine, _, host, window) = makeHostedShell(
            spaceIDs: [space1ID, space2ID],
            settings: BrowserSettings(
                theme: .dark,
                tabArchitecture: .verticalSidebar,
                newTabMode: .commandBar
            )
        )

        let pageAURL = fixtures.originA.url(for: "/page-a")
        let pageBURL = fixtures.originA.url(for: "/page-b")
        let space2URL = fixtures.originB.url(for: "/page-b")

        // Load live /page-a tab in Space 1.
        engine.selectSpace(id: space1ID)
        let pageATabID = engine.activeTabID
        engine.navigate(input: pageAURL.absoluteString)
        await pumpLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")

        // Fill Space 1 favorites: slot 0 duplicates exact /page-a URL, slot 1 points to /page-b.
        engine.updateFavoriteSlot(spaceID: space1ID, slotIndex: 0, title: "Fixture Page A", url: pageAURL.absoluteString)
        engine.updateFavoriteSlot(spaceID: space1ID, slotIndex: 1, title: "Fixture Page B", url: pageBURL.absoluteString)

        // Fill Space 2 favorite with distinct title/URL to prove strict Space isolation.
        engine.updateFavoriteSlot(spaceID: space2ID, slotIndex: 0, title: "Space Two Secret Fixture", url: space2URL.absoluteString)

        // 1. Search matching both "Fixture Page A" and "Fixture Page B" in normal in-place mode.
        let inPlaceResults = engine.searchCommands(query: "Fixture Page", openInNewTab: false)

        let openTabPageAIndex = inPlaceResults.firstIndex(where: {
            $0.kind == .openTab && $0.tabID == pageATabID
        })
        let favoritePageBIndex = inPlaceResults.firstIndex(where: {
            $0.kind == .favorite && $0.url == pageBURL.absoluteString
        })
        let duplicateFavoritePageA = inPlaceResults.first(where: {
            $0.kind == .favorite && $0.url == pageAURL.absoluteString
        })
        let leakedSpace2Item = inPlaceResults.first(where: {
            $0.url == space2URL.absoluteString || $0.title.contains("Space Two Secret")
        })

        let resolvedOpenTabIndex = try XCTUnwrap(openTabPageAIndex, "Expected live /page-a open tab in results")
        let resolvedFavoriteBIndex = try XCTUnwrap(favoritePageBIndex, "Expected /page-b favorite in results")
        XCTAssertLessThan(
            resolvedOpenTabIndex,
            resolvedFavoriteBIndex,
            "Open tab must rank ahead of favorite rows"
        )
        XCTAssertNil(
            duplicateFavoritePageA,
            "Exact URL deduplication must omit favorite row when matching open tab already exists"
        )
        XCTAssertNil(
            leakedSpace2Item,
            "Command search in Space 1 must never include favorites from Space 2"
        )

        // 2. Verify Space 2 isolation directly.
        let space2LeakQuery = engine.searchCommands(query: "Space Two Secret", openInNewTab: false)
        XCTAssertFalse(
            space2LeakQuery.contains(where: { $0.kind == .favorite }),
            "Space 2 favorites must remain invisible while Space 1 is active"
        )

        // 3. Verify `newTabMode == .commandBar` with `openInNewTab: true`.
        XCTAssertEqual(engine.settings.newTabMode, .commandBar)
        let newTabResults = engine.searchCommands(query: "Fixture Page", openInNewTab: true)

        let newTabOpenRow = try XCTUnwrap(newTabResults.first(where: { $0.kind == .openTab && $0.tabID == pageATabID }))
        let newTabFavRow = try XCTUnwrap(newTabResults.first(where: { $0.kind == .favorite && $0.url == pageBURL.absoluteString }))

        XCTAssertTrue(newTabOpenRow.subtitle.hasPrefix("Switch to open tab"))
        XCTAssertTrue(newTabFavRow.subtitle.hasPrefix("Open in New Tab"))
        XCTAssertNil(
            newTabResults.first(where: { $0.kind == .favorite && $0.url == pageAURL.absoluteString }),
            "Deduplication must also hold in openInNewTab command-bar mode"
        )

        // Executing the favorite in new-tab mode opens /page-b in a new tab without replacing /page-a.
        let selectedURL = try XCTUnwrap(newTabFavRow.url)
        engine.navigate(input: selectedURL, inNewTab: true)
        await pumpLayout(in: host, window: window)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-b")

        XCTAssertEqual(engine.tabs(inSpace: space1ID).count, 2)
        XCTAssertNotEqual(engine.activeTabID, pageATabID)
        XCTAssertEqual(engine.activeTab.url?.path, "/page-b")
        XCTAssertEqual(engine.tabStore.tab(withID: pageATabID)?.url?.path, "/page-a")
    }

    // MARK: - Helpers

    private func makeHostedShell(
        spaceIDs: [UUID] = [UUID()],
        settings: BrowserSettings = .default
    ) -> (BrowserEngine, Phase2ShellHostState, NSHostingView<Phase2ShellTestHostView>, NSWindow) {
        disposableSpaceIDs.append(contentsOf: spaceIDs)
        let spaces = spaceIDs.enumerated().map { index, id in
            BrowserSpace(
                id: id,
                name: "Phase2 Space \(index + 1)",
                dotColorHexDark: "#60A5FA",
                dotColorHexLight: "#2563EB",
                sortOrder: index
            )
        }
        let tabStore = TabStore(spaces: spaces, activeSpaceID: spaces[0].id)
        XCTAssertTrue(
            BrowserSpace.productionSeedIDs.isDisjoint(with: Set(spaces.map(\.id))),
            "Phase 2 integration tests must only use disposable Space UUIDs"
        )
        let engine = BrowserEngine(
            runtime: RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected),
            tabStore: tabStore,
            registry: WebViewRegistry(),
            urlResolver: URLResolver(),
            commandSearch: CommandSearchEngine(),
            settings: settings
        )

        let state = Phase2ShellHostState()
        let host = NSHostingView(rootView: Phase2ShellTestHostView(engine: engine, hostState: state))
        host.frame = NSRect(x: 0, y: 0, width: 1140, height: 740)

        let window = NSWindow(
            contentRect: NSRect(x: -2400, y: -2400, width: 1140, height: 740),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()

        self.activeEngine = engine
        self.hostState = state
        self.hostingView = host
        self.testWindow = window

        return (engine, state, host, window)
    }

    private func pumpLayout(
        in hostingView: NSView,
        window: NSWindow
    ) async {
        hostingView.needsLayout = true
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        await Task.yield()
        autoreleasepool {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
    }

    private func settleLayoutSynchronously(
        in hostingView: NSView,
        window: NSWindow
    ) {
        hostingView.needsLayout = true
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        autoreleasepool {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.002))
        }
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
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

private extension BrowserEngine {
    func tabs(inSpace spaceID: UUID) -> [BrowserTab] {
        tabStore.tabs(inSpace: spaceID)
    }
}
