import AppKit
import Foundation
import GRDB
import Observation
import QuartzCore
import SwiftUI
import WebKit
import XCTest
@testable import SequoiaBrowser

private final class Phase6WeakRef<Object: AnyObject> {
    weak var value: Object?
    init(_ value: Object?) {
        self.value = value
    }
}

private struct Phase6CaptureArtifactEntry: Sendable, Codable {
    let filename: String
    let pixelWidth: Int
    let pixelHeight: Int
    let byteCount: Int
    let distinctSampledColors: Int
}

private struct Phase6CaptureManifest: Sendable, Codable {
    let generatedAt: String
    let scaleFactor: Int
    let artifacts: [Phase6CaptureArtifactEntry]
}

@MainActor
@Observable
private final class Phase6ShellHostState {
    var isCommandPalettePresented: Bool = false
    var commandPaletteOpensInNewTab: Bool = false
    var isSettingsPresented: Bool = false
    var isDownloadsPresented: Bool = false
    var isBookmarksPresented: Bool = false
    var isMusicPresented: Bool = false
    var addressFocusRequestID: UUID = UUID()
}

@MainActor
private struct Phase6ShellTestHostView<ExtraOverlay: View>: View {
    let engine: BrowserEngine
    let musicController: MusicController
    @Bindable var hostState: Phase6ShellHostState
    let fixedClockDate: Date
    private let extraOverlay: () -> ExtraOverlay

    init(
        engine: BrowserEngine,
        musicController: MusicController,
        hostState: Phase6ShellHostState,
        fixedClockDate: Date,
        @ViewBuilder extraOverlay: @escaping () -> ExtraOverlay
    ) {
        self.engine = engine
        self.musicController = musicController
        self.hostState = hostState
        self.fixedClockDate = fixedClockDate
        self.extraOverlay = extraOverlay
    }

    var body: some View {
        BrowserShellView(
            engine: engine,
            isCommandPalettePresented: $hostState.isCommandPalettePresented,
            commandPaletteOpensInNewTab: $hostState.commandPaletteOpensInNewTab,
            isSettingsPresented: $hostState.isSettingsPresented,
            isDownloadsPresented: $hostState.isDownloadsPresented,
            isBookmarksPresented: $hostState.isBookmarksPresented,
            musicController: musicController,
            isMusicPresented: $hostState.isMusicPresented,
            addressFocusRequestID: hostState.addressFocusRequestID,
            fixedClockDate: fixedClockDate,
            extraOverlay: extraOverlay
        )
    }
}

@MainActor
private struct Phase6AllFivePalettesShowcaseView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sequoia Browser — Phase 6 Visual System Audit")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.white)
                    Text("All 5 Curated Palettes & 4 Vector Brand Marks (2x Retina)")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(hex: "#A1A1AA"))
                }
                Spacer()
                Text("v0.1.0")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(hex: "#D4D4D8"))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    )
            }

            HStack(spacing: 12) {
                ForEach(PaletteID.allCases) { paletteID in
                    let tokens = paletteID.tokens
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            BrandLogoView(
                                logoID: .prismSlash,
                                paletteID: paletteID,
                                isDark: true,
                                variant: .squircle,
                                size: 36
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(paletteID.displayName)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.white)
                                    .lineLimit(1)
                                Text(paletteID.rawValue)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(Color(hex: "#A1A1AA"))
                            }
                        }

                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(tokens.accent(isDark: true))
                                .frame(height: 22)
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(tokens.accentSoft(isDark: true))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(tokens.accent(isDark: true).opacity(0.5), lineWidth: 1)
                                )
                                .frame(height: 22)
                        }

                        HStack(spacing: 6) {
                            Text("Active")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(tokens.accentForeground(isDark: true))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(tokens.accent(isDark: true))
                                )
                            Spacer()
                            Circle()
                                .fill(tokens.accent(isDark: false))
                                .frame(width: 10, height: 10)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white.opacity(0.05))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                            )
                    )
                }
            }

            HStack(spacing: 14) {
                ForEach(BrandLogoID.allCases) { logoID in
                    HStack(spacing: 12) {
                        BrandLogoView(
                            logoID: logoID,
                            paletteID: .macosBlue,
                            isDark: true,
                            variant: .squircle,
                            size: 42
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(logoID.displayName)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Color.white)
                            Text(logoID.subtitle)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color(hex: "#A1A1AA"))
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.04))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                            )
                    )
                }
            }
        }
        .padding(24)
        .frame(width: 960, height: 440, alignment: .topLeading)
        .background(Color(hex: "#141519"))
    }
}

@MainActor
final class Phase6StabilityAndVisualAuditTests: XCTestCase {
    private var fixtures: FixtureEnvironment?
    private var testWindows: [NSWindow] = []
    private var containerView: WebViewContainerView?
    private var activeEngines: [BrowserEngine] = []
    private var trackedMusicControllers: [MusicController] = []
    private var trackedDatabases: [BrowserDatabase] = []
    private var disposableSpaceIDs: [UUID] = []
    private var temporaryDirectories: [URL] = []

    private static let fixedAuditClockDate: Date = {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = 2026
        components.month = 6
        components.day = 15
        components.hour = 9
        components.minute = 41
        components.second = 0
        return components.date ?? Date(timeIntervalSince1970: 1_781_516_460)
    }()

    override func setUp() async throws {
        try await super.setUp()
        fixtures = nil
        testWindows = []
        containerView = nil
        activeEngines = []
        trackedMusicControllers = []
        trackedDatabases = []
        disposableSpaceIDs = []
        temporaryDirectories = []
    }

    override func tearDown() async throws {
        // Step 1: Detach hosted views and close all test windows.
        containerView?.detachIfCurrentlyHosting()
        containerView = nil
        var windowsToClose = testWindows
        testWindows.removeAll()
        for window in windowsToClose {
            window.makeFirstResponder(nil)
            window.contentView = nil
            window.close()
        }

        // Step 2: Shut down all tracked MusicControllers cleanly.
        var controllersToShutdown = trackedMusicControllers
        trackedMusicControllers.removeAll()
        for controller in controllersToShutdown {
            controller.shutdown()
        }

        // Step 3: Shut down engines, clear disposable website data, close engine storage,
        // and remove tracked persistent WKWebsiteDataStores.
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

        // Step 5: Explicitly close every tracked BrowserDatabase.
        var databasesToClose = trackedDatabases
        trackedDatabases.removeAll()
        for db in databasesToClose {
            try? await db.closeStorage()
        }

        // Step 6: Release strong references and drain RunLoop so ARC & SQLite vnodes release completely.
        windowsToClose.removeAll()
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

    // MARK: - Test 1: 30 Tabs Across 3 Spaces Session Recovery & Strict Lazy Restore (Issue #4)

    func testPhase6ThirtyTabsAcrossThreeSpacesSessionRecoveryAndLazyRestore() async throws {
        let env = try await resolveFixtures()
        let tempRoot = try makeTempDirectory(prefix: "p6-30-tabs-recovery")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")

        let spaces = BrowserSpace.makeDisposableTestSeeds()
        XCTAssertEqual(spaces.count, 3)
        XCTAssertTrue(
            BrowserSpace.productionSeedIDs.isDisjoint(with: Set(spaces.map(\.id))),
            "Phase 6 tests must never reuse production Space UUIDs"
        )
        let engID = spaces[0].id
        let designID = spaces[1].id
        let readingID = spaces[2].id

        let container = makeOffscreenWebViewWindow()

        let pageAURL = env.originA.url(for: "/page-a")
        let pageBURL = env.originA.url(for: "/page-b")
        let findURL = env.originA.url(for: "/find-page")
        let extraPaths = ["/", "/storage", "/redirect-target", "/echo-ua", "/form-post", "/popup-opener", "/page-b"]

        var expectedOrderBySpace: [UUID: [UUID]] = [:]
        var expectedLocalPinIDs: Set<UUID> = []
        var expectedSharedPinID: UUID!
        var expectedSelectedBySpace: [UUID: UUID] = [:]
        var foregroundTabID: UUID!
        var backgroundTargetTabID: UUID!

        // Phase A: Populate 30 tabs across 3 disposable Spaces (10 per Space), persist, verify integrity, close DB #1.
        do {
            let db1 = try makeTrackedDatabase(at: dbURL)
            let engine1 = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: db1)

            // Space 0 (Engineering): 10 tabs total
            // 1. Active foreground tab -> /page-a (live loaded)
            foregroundTabID = engine1.activeTabID
            engine1.navigate(input: pageAURL.absoluteString)
            container.attach(engine1.activeWebView)
            try await waitForNavigation(on: engine1, expectedPercentEncodedPath: "/page-a")

            // 2. Local pinned tab -> /page-b
            let engLocalPin = engine1.openNewTab(
                in: .space(engID),
                url: pageBURL,
                title: "Eng Local Pin",
                activate: false,
                isPendingLazyLoad: true
            )
            engine1.togglePin(tabID: engLocalPin.id)
            expectedLocalPinIDs.insert(engLocalPin.id)

            // 3. Shared cross-Space pin -> /find-page (creates 1 mirror in Design and 1 mirror in Reading)
            let engSharedTab = engine1.openNewTab(
                in: .space(engID),
                url: findURL,
                title: "Shared Pin Guide",
                activate: false,
                isPendingLazyLoad: true
            )
            engine1.sharePinAcrossSpaces(tabID: engSharedTab.id)
            expectedSharedPinID = try XCTUnwrap(engine1.globalPins.first?.id)

            // 4. Start Page tab
            _ = engine1.openNewTab(in: .space(engID), url: nil, activate: false)

            // 5..10. Six normal loopback tabs in Engineering
            for idx in 0..<6 {
                let url = env.originA.url(for: "\(extraPaths[idx])?space=eng&slot=\(idx)")
                let tab = engine1.openNewTab(
                    in: .space(engID),
                    url: url,
                    title: "Eng Tab \(idx + 5)",
                    activate: false,
                    isPendingLazyLoad: true
                )
                if idx == 0 {
                    backgroundTargetTabID = tab.id
                }
            }

            // Space 1 (Design): already has 1 shared pin mirror; add 9 more -> 10 tabs total
            let designLocalPin = engine1.openNewTab(
                in: .space(designID),
                url: env.originA.url(for: "/page-b?space=design&pin=1"),
                title: "Design Local Pin",
                activate: false,
                isPendingLazyLoad: true
            )
            engine1.togglePin(tabID: designLocalPin.id)
            expectedLocalPinIDs.insert(designLocalPin.id)

            _ = engine1.openNewTab(in: .space(designID), url: nil, activate: false)

            var designSelectedID: UUID!
            for idx in 0..<7 {
                let url = env.originA.url(for: "\(extraPaths[idx])?space=design&slot=\(idx)")
                let tab = engine1.openNewTab(
                    in: .space(designID),
                    url: url,
                    title: "Design Tab \(idx + 4)",
                    activate: false,
                    isPendingLazyLoad: true
                )
                if idx == 2 {
                    designSelectedID = tab.id
                }
            }

            // Space 2 (Reading): already has 1 shared pin mirror; add 9 more -> 10 tabs total
            let readingLocalPin = engine1.openNewTab(
                in: .space(readingID),
                url: env.originA.url(for: "/page-b?space=reading&pin=1"),
                title: "Reading Local Pin",
                activate: false,
                isPendingLazyLoad: true
            )
            engine1.togglePin(tabID: readingLocalPin.id)
            expectedLocalPinIDs.insert(readingLocalPin.id)

            _ = engine1.openNewTab(in: .space(readingID), url: nil, activate: false)

            var readingSelectedID: UUID!
            for idx in 0..<7 {
                let url = env.originA.url(for: "\(extraPaths[idx])?space=reading&slot=\(idx)")
                let tab = engine1.openNewTab(
                    in: .space(readingID),
                    url: url,
                    title: "Reading Tab \(idx + 4)",
                    activate: false,
                    isPendingLazyLoad: true
                )
                if idx == 3 {
                    readingSelectedID = tab.id
                }
            }

            // Set deterministic selected tabs per Space while keeping Engineering foreground active.
            _ = engine1.tabStore.selectTab(id: designSelectedID)
            _ = engine1.tabStore.selectTab(id: readingSelectedID)
            _ = engine1.tabStore.selectTab(id: foregroundTabID)
            XCTAssertEqual(engine1.activeSpaceID, engID)
            XCTAssertEqual(engine1.activeTabID, foregroundTabID)

            // Confirm exact 30 normal tabs (10 per Space) before persisting.
            XCTAssertEqual(engine1.tabs.filter { !$0.isPrivate }.count, 30)
            for sid in [engID, designID, readingID] {
                let spaceTabs = engine1.tabStore.tabs(inSpace: sid)
                XCTAssertEqual(spaceTabs.count, 10, "Expected 10 tabs in Space \(sid)")
                expectedOrderBySpace[sid] = spaceTabs.map(\.id)
                expectedSelectedBySpace[sid] = engine1.tabStore.selectedTabBySpace[sid]
            }

            await engine1.persistSessionNow()
            let integrityBeforeClose = try await db1.executeTestRead { rawDB in
                try String.fetchOne(rawDB, sql: "PRAGMA integrity_check") ?? ""
            }
            XCTAssertEqual(integrityBeforeClose, "ok")

            // Explicitly shut down Engine #1 and close DB #1 before reopening.
            container.detachIfCurrentlyHosting()
            await engine1.shutdownAndCloseStorage()
            try await db1.closeStorage()
        }

        // Phase B: Reset fixture stats, reopen exact SQLite file in DB #2 + Engine #2, restore session.
        try await env.resetAll()
        let db2 = try makeTrackedDatabase(at: dbURL)
        let engine2 = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: db2)
        await engine2.restoreSession()

        XCTAssertEqual(engine2.sessionRestoreStatus, .restored)
        XCTAssertEqual(engine2.spaces.map(\.id), [engID, designID, readingID])
        XCTAssertEqual(engine2.activeSpaceID, engID)
        XCTAssertEqual(engine2.activeTabID, foregroundTabID)
        XCTAssertEqual(engine2.globalPins.map(\.id), [expectedSharedPinID])

        let restoredNormalTabs = engine2.tabs.filter { !$0.isPrivate }
        XCTAssertEqual(restoredNormalTabs.count, 30, "All 30 tabs across 3 Spaces must restore cleanly")

        for sid in [engID, designID, readingID] {
            let spaceTabs = engine2.tabStore.tabs(inSpace: sid)
            XCTAssertEqual(spaceTabs.count, 10)
            XCTAssertEqual(spaceTabs.map(\.id), expectedOrderBySpace[sid], "Tab UUIDs and sort order must match")
            XCTAssertEqual(engine2.tabStore.selectedTabBySpace[sid], expectedSelectedBySpace[sid])
            XCTAssertTrue(spaceTabs.contains(where: { $0.isPinned && $0.pinID == expectedSharedPinID }))
        }
        for localPinID in expectedLocalPinIDs {
            let restoredPin = try XCTUnwrap(engine2.tabStore.tab(withID: localPinID))
            XCTAssertTrue(restoredPin.isPinned)
            XCTAssertNil(restoredPin.pinID)
        }

        // Wait for the ONLY foreground active tab (/page-a) to finish loading.
        container.attach(engine2.activeWebView)
        try await waitForNavigation(on: engine2, expectedPercentEncodedPath: "/page-a")

        let statsAfterRestore = try await env.originA.fetchStats()
        XCTAssertEqual(
            statsAfterRestore.requestCount(forPath: "/page-a"),
            1,
            "Foreground active tab must load exactly once on restore"
        )
        XCTAssertEqual(
            engine2.registry.liveWebViewCount,
            1,
            "Strictly ONLY the 1 active foreground tab may instantiate a live WKWebView on restore"
        )

        for tab in restoredNormalTabs where tab.id != foregroundTabID {
            XCTAssertNil(
                engine2.registry.existingWebView(for: tab.id),
                "Background restored tab must not instantiate a live WKWebView before activation"
            )
            if !tab.isStartPage {
                XCTAssertTrue(
                    tab.isPendingLazyLoad,
                    "Every background non-StartPage tab must remain lazy-loaded until selected"
                )
            }
        }

        // Selecting a restored background tab triggers lazy load on demand.
        engine2.selectTab(id: backgroundTargetTabID)
        container.attach(engine2.activeWebView)
        try await waitForNavigation(on: engine2, expectedPercentEncodedPath: "/")
        XCTAssertEqual(engine2.registry.liveWebViewCount, 2)
        XCTAssertFalse(engine2.activeTab.isPendingLazyLoad)

        // Capture weak refs to all live WebViews, close all 30 tabs, and verify ZERO leaked WebViews.
        let weakRefs: [Phase6WeakRef<WKWebView>] = autoreleasepool {
            engine2.tabs.compactMap { tab in
                engine2.registry.existingWebView(for: tab.id).map { Phase6WeakRef($0) }
            }
        }
        XCTAssertEqual(weakRefs.count, 2)

        let allRestoredIDs = engine2.tabs.map(\.id)
        autoreleasepool {
            container.detachIfCurrentlyHosting()
            for tabID in allRestoredIDs {
                engine2.closeTab(id: tabID)
            }
        }
        XCTAssertEqual(engine2.registry.liveWebViewCount, 0)

        try await waitUntilAsync(timeout: 6.0, description: "all live WebViews deallocate cleanly after closing 30 tabs") {
            await self.drainMainRunLoop(milliseconds: 40)
            return weakRefs.allSatisfy { $0.value == nil }
        }
    }

    // MARK: - Test 2: Populated Legacy v1 -> v4 Profile Upgrade Preserves All User Data

    func testPhase6PopulatedLegacyV1ToV4ProfileUpgradePreservesAllUserData() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p6-legacy-v1-to-v4")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")

        let baseSeeds = BrowserSpace.makeDisposableTestSeeds()
        let customSpace = BrowserSpace(
            id: UUID(),
            name: "Research Legacy",
            dotColorHexDark: "#22D3EE",
            dotColorHexLight: "#0891B2",
            sortOrder: 3
        )
        let allFourSpaces = baseSeeds + [customSpace]
        XCTAssertTrue(BrowserSpace.productionSeedIDs.isDisjoint(with: Set(allFourSpaces.map(\.id))))

        let engID = baseSeeds[0].id
        let designID = baseSeeds[1].id
        let readingID = baseSeeds[2].id
        let customID = customSpace.id

        let globalPinID = UUID()
        let engPinTabID = UUID()
        let engNormalTabID = UUID()
        let designPinTabID = UUID()
        let readingTabID = UUID()
        let customTabID = UUID()
        let downloadID = UUID()
        let ts = 1_750_000_000.0

        // Step A: Create a populated v1_initial_schema database directly (NO isPinned column, NO site_exceptions, empty FTS).
        do {
            var config = Configuration()
            config.prepareDatabase { db in
                try db.execute(sql: "PRAGMA foreign_keys = ON")
            }
            let v1Pool = try DatabasePool(path: dbURL.path, configuration: config)
            try BrowserDatabase.makeSchemaOnlyMigrator().migrate(v1Pool)

            try await v1Pool.write { rawDB in
                // Replace default v1 production seed spaces with 4 disposable Spaces.
                try rawDB.execute(sql: "DELETE FROM spaces")
                for space in allFourSpaces {
                    try rawDB.execute(
                        sql: """
                        INSERT INTO spaces(id, name, dotColorHexDark, dotColorHexLight, sortOrder)
                        VALUES (?, ?, ?, ?, ?)
                        """,
                        arguments: [
                            space.id.uuidString,
                            space.name,
                            space.dotColorHexDark,
                            space.dotColorHexLight,
                            space.sortOrder,
                        ]
                    )
                }

                // Shared global pin
                try rawDB.execute(
                    sql: """
                    INSERT INTO global_pins(id, url, title, sortOrder)
                    VALUES (?, ?, ?, 0)
                    """,
                    arguments: [globalPinID.uuidString, "https://docs.example.test/pin", "Legacy Shared Pin"]
                )

                // v1 saved_tabs (note: NO isPinned column exists in v1_initial_schema!)
                let savedRows: [(UUID, UUID, UUID?, String, String?, Int)] = [
                    (engPinTabID, engID, globalPinID, "Legacy Shared Pin", "https://docs.example.test/pin", 0),
                    (engNormalTabID, engID, nil, "Legacy Engineering Tab", "https://eng.example.test/home", 1),
                    (designPinTabID, designID, globalPinID, "Legacy Shared Pin", "https://docs.example.test/pin", 0),
                    (readingTabID, readingID, nil, "Legacy Reading Article", "https://reading.example.test/post", 0),
                    (customTabID, customID, nil, "Legacy Research Tab", "https://research.example.test/paper", 0),
                ]
                for row in savedRows {
                    try rawDB.execute(
                        sql: """
                        INSERT INTO saved_tabs(id, spaceId, pinId, title, url, sortOrder, lastActiveAt)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """,
                        arguments: [
                            row.0.uuidString,
                            row.1.uuidString,
                            row.2?.uuidString,
                            row.3,
                            row.4,
                            row.5,
                            ts,
                        ]
                    )
                }

                // selected_tabs & session_state
                let selectedPairs: [(UUID, UUID)] = [
                    (engID, engNormalTabID),
                    (designID, designPinTabID),
                    (readingID, readingTabID),
                    (customID, customTabID),
                ]
                for (sid, tid) in selectedPairs {
                    try rawDB.execute(
                        sql: "INSERT INTO selected_tabs(spaceId, tabId) VALUES (?, ?)",
                        arguments: [sid.uuidString, tid.uuidString]
                    )
                }
                try rawDB.execute(
                    sql: "INSERT INTO session_state(singleton, activeSpaceId) VALUES (1, ?)",
                    arguments: [customID.uuidString]
                )

                // Pre-v2 history & bookmarks (including 2 Start Page favorites) with FTS5 intentionally empty!
                try rawDB.execute(
                    sql: """
                    INSERT INTO history_entries(spaceId, url, title, visitCount, lastVisitedAt)
                    VALUES (?, ?, ?, 4, ?)
                    """,
                    arguments: [engID.uuidString, "https://eng.example.test/upgrade-guide", "Legacy Upgrade History Guide", ts]
                )
                try rawDB.execute(
                    sql: """
                    INSERT INTO bookmarks(spaceId, title, url, isStartFavorite, sortOrder, createdAt)
                    VALUES (?, ?, ?, 0, 0, ?)
                    """,
                    arguments: [engID.uuidString, "Legacy Starred Architecture Doc", "https://eng.example.test/arch", ts]
                )
                try rawDB.execute(
                    sql: """
                    INSERT INTO bookmarks(spaceId, title, url, isStartFavorite, sortOrder, createdAt)
                    VALUES (?, ?, ?, 1, 0, ?)
                    """,
                    arguments: [engID.uuidString, "Favorite Alpha", "https://alpha.example.test/", ts]
                )
                try rawDB.execute(
                    sql: """
                    INSERT INTO bookmarks(spaceId, title, url, isStartFavorite, sortOrder, createdAt)
                    VALUES (?, ?, ?, 1, 1, ?)
                    """,
                    arguments: [engID.uuidString, "Favorite Beta", "https://beta.example.test/", ts]
                )

                // Pre-upgrade download record
                try rawDB.execute(
                    sql: """
                    INSERT INTO downloads(id, spaceId, filename, sourceOrigin, destinationBookmark, totalBytes, receivedBytes, startedAt, state)
                    VALUES (?, ?, ?, ?, NULL, 2048, 2048, ?, 'completed')
                    """,
                    arguments: [downloadID.uuidString, customID.uuidString, "legacy-report.pdf", "https://research.example.test", ts]
                )
            }

            let preUpgradeFTS = try await v1Pool.read { rawDB -> (Int, Int) in
                let h = try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM history_fts") ?? -1
                let b = try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM bookmark_fts") ?? -1
                return (h, b)
            }
            XCTAssertEqual(preUpgradeFTS.0, 0, "Pre-v2 history_fts must start empty")
            XCTAssertEqual(preUpgradeFTS.1, 0, "Pre-v2 bookmark_fts must start empty")

            try v1Pool.close()
        }

        // Step B: Open exact same SQLite file with production BrowserDatabase (runs v2, v3, v4 migrations).
        let upgradedDB = try makeTrackedDatabase(at: dbURL)

        let integrityAndFK = try await upgradedDB.executeTestRead { rawDB -> (String, Int) in
            let integrity = try String.fetchOne(rawDB, sql: "PRAGMA integrity_check") ?? ""
            let fkViolations = try Row.fetchAll(rawDB, sql: "PRAGMA foreign_key_check").count
            return (integrity, fkViolations)
        }
        XCTAssertEqual(integrityAndFK.0, "ok", "Upgraded database must pass PRAGMA integrity_check")
        XCTAssertEqual(integrityAndFK.1, 0, "Upgraded database must have zero foreign key violations")

        // Verify full SessionSnapshot preserved (4 Spaces, global pins, v3 isPinned on shared pins, selected tabs, active Space).
        let optionalSnapshot = try await upgradedDB.loadSessionSnapshot()
        let snapshot = try XCTUnwrap(optionalSnapshot)
        XCTAssertEqual(snapshot.spaces.map(\.id), allFourSpaces.map(\.id))
        XCTAssertEqual(snapshot.spaces.map(\.name), allFourSpaces.map(\.name))
        XCTAssertEqual(snapshot.activeSpaceID, customID)
        XCTAssertEqual(snapshot.globalPins.map(\.id), [globalPinID])
        XCTAssertEqual(snapshot.savedTabs.count, 5)
        XCTAssertEqual(snapshot.selectedTabBySpace[engID], engNormalTabID)
        XCTAssertEqual(snapshot.selectedTabBySpace[designID], designPinTabID)
        XCTAssertEqual(snapshot.selectedTabBySpace[readingID], readingTabID)
        XCTAssertEqual(snapshot.selectedTabBySpace[customID], customTabID)

        let upgradedEngPinTab = try XCTUnwrap(snapshot.savedTabs.first(where: { $0.id == engPinTabID }))
        XCTAssertTrue(upgradedEngPinTab.isPinned, "v3_saved_tabs_is_pinned must backfill isPinned == true on shared pins")
        XCTAssertEqual(upgradedEngPinTab.pinID, globalPinID)
        let upgradedEngNormalTab = try XCTUnwrap(snapshot.savedTabs.first(where: { $0.id == engNormalTabID }))
        XCTAssertFalse(upgradedEngNormalTab.isPinned)

        // Verify v2_fts_backfill indexed pre-upgrade history & bookmarks.
        let historyMatches = try await upgradedDB.searchHistory(spaceID: engID, query: "Upgrade", limit: 10)
        XCTAssertEqual(historyMatches.count, 1)
        XCTAssertEqual(historyMatches.first?.url, "https://eng.example.test/upgrade-guide")

        let bookmarkMatches = try await upgradedDB.searchBookmarks(spaceID: engID, query: "Architecture", limit: 10)
        XCTAssertEqual(bookmarkMatches.count, 1)
        XCTAssertEqual(bookmarkMatches.first?.url, "https://eng.example.test/arch")

        // Verify Start Page favorites & downloads survived intact.
        let favorites = try await upgradedDB.listStartFavorites(spaceID: engID)
        XCTAssertEqual(favorites.count, 2)
        XCTAssertEqual(favorites.map(\.title), ["Favorite Alpha", "Favorite Beta"])

        let downloads = try await upgradedDB.listDownloads(spaceID: customID)
        XCTAssertEqual(downloads.count, 1)
        XCTAssertEqual(downloads.first?.id, downloadID)
        XCTAssertEqual(downloads.first?.filename, "legacy-report.pdf")

        // Verify v4_phase4_site_exceptions table is live & writable.
        let exception = SiteProtectionException(spaceID: customID, host: "research.example.test", isProtectionDisabled: true)
        try await upgradedDB.upsertSiteException(exception)
        let listedExceptions = try await upgradedDB.listSiteExceptions(spaceID: customID)
        XCTAssertEqual(listedExceptions.count, 1)
        XCTAssertEqual(listedExceptions.first?.host, "research.example.test")

        try await upgradedDB.closeStorage()
    }

    // MARK: - Test 3: Complete Keyboard Contract (Contract D) & Focus Invariants

    func testPhase6CompleteKeyboardContractAndFocusInvariants() async throws {
        let env = try await resolveFixtures()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        let designID = spaces[1].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: engID)
        let container = makeOffscreenWebViewWindow()

        // 1. ⌘T in .startPage mode vs .commandBar mode
        var isCommandPalettePresented = false
        var commandPaletteOpensInNewTab = false
        func simulateCmdT() {
            switch engine.settings.newTabMode {
            case .startPage:
                engine.openNewTab()
            case .commandBar:
                commandPaletteOpensInNewTab = true
                isCommandPalettePresented = true
            }
        }

        XCTAssertEqual(engine.settings.newTabMode, .startPage)
        let countBeforeCmdT = engine.tabStore.tabs(inSpace: engID).count
        simulateCmdT()
        XCTAssertEqual(engine.tabStore.tabs(inSpace: engID).count, countBeforeCmdT + 1)
        XCTAssertTrue(engine.activeTab.isStartPage)

        engine.updateSettings { $0.newTabMode = .commandBar }
        let countBeforeCmdTCommandBar = engine.tabStore.tabs(inSpace: engID).count
        simulateCmdT()
        XCTAssertTrue(isCommandPalettePresented)
        XCTAssertTrue(commandPaletteOpensInNewTab)
        XCTAssertEqual(engine.tabStore.tabs(inSpace: engID).count, countBeforeCmdTCommandBar)
        engine.updateSettings { $0.newTabMode = .startPage }

        // 2. ⌘W active-neighbor selection & final-tab clean Start Page
        let tabA = engine.openNewTab(in: .space(engID), url: env.originA.url(for: "/page-a"), activate: true, isPendingLazyLoad: true)
        let tabB = engine.openNewTab(in: .space(engID), url: env.originA.url(for: "/page-b"), activate: true, isPendingLazyLoad: true)
        let tabC = engine.openNewTab(in: .space(engID), url: env.originA.url(for: "/find-page"), activate: true, isPendingLazyLoad: true)
        engine.selectTab(id: tabB.id)
        engine.closeTab() // ⌘W closes tabB -> selects neighbor tabC
        XCTAssertEqual(engine.activeTabID, tabC.id)

        // Close all tabs in Design Space -> final tab spawns fresh clean Start Page so Space is never empty.
        engine.selectSpace(id: designID)
        let onlyDesignTabID = engine.activeTabID
        engine.closeTab(id: onlyDesignTabID)
        XCTAssertEqual(engine.tabStore.tabs(inSpace: designID).count, 1)
        XCTAssertTrue(engine.activeTab.isStartPage)
        XCTAssertNotEqual(engine.activeTabID, onlyDesignTabID)

        // 3. ⇧⌘T reopen closed tabs up to 25-entry cap, strictly normal Spaces only
        engine.selectSpace(id: engID)
        engine.tabStore.clearClosedTabs(inSpace: engID)
        for idx in 0..<30 {
            let url = env.originA.url(for: "/page-a?closed=\(idx)")
            let t = engine.openNewTab(in: .space(engID), url: url, title: "Closed \(idx)", activate: false, isPendingLazyLoad: true)
            engine.closeTab(id: t.id)
        }
        let closedStack = engine.tabStore.closedTabs(inSpace: engID)
        XCTAssertEqual(closedStack.count, TabStore.maxClosedTabsPerSpace, "Closed tab undo stack must cap at 25 entries")
        XCTAssertEqual(closedStack.last?.url?.absoluteString, env.originA.url(for: "/page-a?closed=29").absoluteString)
        XCTAssertEqual(closedStack.first?.url?.absoluteString, env.originA.url(for: "/page-a?closed=5").absoluteString)

        let reopened = engine.reopenClosedTab()
        XCTAssertEqual(reopened?.url?.absoluteString, env.originA.url(for: "/page-a?closed=29").absoluteString)

        // 4. ⇧⌘N isolated Private tab (never persisted, cannot reopen normal closed tabs while in Private)
        let privateTab = engine.openNewPrivateTab(url: env.originA.url(for: "/page-b"))
        XCTAssertTrue(privateTab.isPrivate)
        XCTAssertFalse(engine.canReopenClosedTab)
        XCTAssertNil(engine.reopenClosedTab())
        let snapshotWhilePrivate = engine.makeSessionSnapshot()
        XCTAssertFalse(snapshotWhilePrivate.savedTabs.contains(where: { $0.id == privateTab.id }))

        // ⌘D bookmark toggle blocked on Private tab
        engine.toggleBookmarkForCurrentTab()
        XCTAssertFalse(engine.isCurrentTabBookmarked)
        engine.closeActivePrivateSession()

        // 5. ⌘B sidebar collapse/expand toggle
        XCTAssertEqual(engine.settings.tabArchitecture, .verticalSidebar)
        XCTAssertFalse(engine.settings.sidebarCollapsed)
        engine.toggleSidebarCollapsed()
        XCTAssertTrue(engine.settings.sidebarCollapsed)
        engine.toggleSidebarCollapsed()
        XCTAssertFalse(engine.settings.sidebarCollapsed)
        engine.setTabArchitecture(.compactTop)
        engine.toggleSidebarCollapsed()
        XCTAssertEqual(engine.settings.tabArchitecture, .verticalSidebar)
        XCTAssertFalse(engine.settings.sidebarCollapsed)

        // 6. ⌘D bookmark toggle blocked on Start Page, active on normal loaded tab
        let startTab = engine.openNewTab(in: .space(engID), url: nil, activate: true)
        XCTAssertTrue(startTab.isStartPage)
        engine.toggleBookmarkForCurrentTab()
        XCTAssertFalse(engine.isCurrentTabBookmarked)

        engine.navigate(input: env.originA.url(for: "/page-a").absoluteString)
        container.attach(engine.activeWebView)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")
        engine.toggleBookmarkForCurrentTab()
        XCTAssertTrue(engine.isCurrentTabBookmarked)
        engine.toggleBookmarkForCurrentTab()
        XCTAssertFalse(engine.isCurrentTabBookmarked)

        // 7. ⌘+ / ⌘- / ⌘0 pageZoom controls
        XCTAssertEqual(engine.activeTab.pageZoom, 1.0, accuracy: 0.001)
        engine.zoomIn()
        XCTAssertEqual(engine.activeTab.pageZoom, 1.1, accuracy: 0.001)
        engine.zoomIn()
        XCTAssertEqual(engine.activeTab.pageZoom, 1.2, accuracy: 0.001)
        engine.zoomOut()
        XCTAssertEqual(engine.activeTab.pageZoom, 1.1, accuracy: 0.001)
        engine.resetZoom()
        XCTAssertEqual(engine.activeTab.pageZoom, 1.0, accuracy: 0.001)

        // 8. ⌃Tab / ⌃⇧Tab cyclic tab switching + ⌘1–⌘9 tab selection (9 = last tab)
        let visibleBefore = engine.activeVisibleTabs
        XCTAssertGreaterThanOrEqual(visibleBefore.count, 3)
        let firstID = visibleBefore[0].id
        let secondID = visibleBefore[1].id
        let lastID = visibleBefore[visibleBefore.count - 1].id

        engine.selectTabAtNumberKey(1)
        XCTAssertEqual(engine.activeTabID, firstID)
        engine.selectNextTab()
        XCTAssertEqual(engine.activeTabID, secondID)
        engine.selectPreviousTab()
        XCTAssertEqual(engine.activeTabID, firstID)
        engine.selectPreviousTab() // wraps around to last tab in active Space
        XCTAssertEqual(engine.activeTabID, lastID)
        engine.selectNextTab() // wraps around to first tab in active Space
        XCTAssertEqual(engine.activeTabID, firstID)

        engine.selectTabAtNumberKey(9)
        XCTAssertEqual(engine.activeTabID, lastID, "⌘9 must select the last visible tab")

        // 9. Inspect live NSApp.mainMenu (strictly sandbox-safe, zero ~/Desktop reads):
        //    Verify Music Player binds ⇧⌘M and no non-Window menu overrides macOS Minimize Window (⌘M).
        if let mainMenu = NSApp.mainMenu {
            func inspectMenu(_ menu: NSMenu, topLevelTitle: String) {
                for item in menu.items {
                    let rawKey = item.keyEquivalent
                    let mods = item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
                    let hasShift = mods.contains(.shift) || rawKey == "M"
                    if item.title == "Music Player" {
                        XCTAssertEqual(rawKey.lowercased(), "m", "Music Player menu item must use key 'm'")
                        XCTAssertTrue(
                            mods.contains(.command) && hasShift,
                            "Music Player menu item must bind ⇧⌘M"
                        )
                        XCTAssertFalse(mods.contains(.option) || mods.contains(.control))
                    }
                    if topLevelTitle != "Window", rawKey == "m", mods == [.command] {
                        XCTFail(
                            "Custom menu item '\(item.title)' in '\(topLevelTitle)' must never override macOS Minimize Window (⌘M)"
                        )
                    }
                    if let sub = item.submenu {
                        inspectMenu(sub, topLevelTitle: topLevelTitle)
                    }
                }
            }
            for topItem in mainMenu.items {
                if let sub = topItem.submenu {
                    inspectMenu(sub, topLevelTitle: topItem.title)
                }
            }
        }
        XCTAssertEqual(MusicPlayerPopoverView.shortcutHintLabel, "⇧⌘M")
        _ = tabA
    }

    // MARK: - Test 4: Deterministic 2x Retina Visual Audit Captures (9 PNGs + Manifest)

    func testPhase6Deterministic2xRetinaVisualAuditCaptures() async throws {
        let shouldExport = ProcessInfo.processInfo.environment["SEQUOIA_PHASE6_SCREENSHOT_EXPORT"] == "1"
        let outputDir: URL
        if shouldExport {
            outputDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("SequoiaPhase6VisualExport", isDirectory: true)
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
            print("[Phase6VisualAudit] exportedDir=\(outputDir.path)")
        } else {
            outputDir = try makeTempDirectory(prefix: "p6-visual-audit")
        }

        var manifestEntries: [Phase6CaptureArtifactEntry] = []

        // 1. dark-vertical-sidebar-music-shield.png (1180x760 -> 2360x1520)
        do {
            let (engine, music) = makeVisualAuditEngineAndMusic(
                theme: .dark,
                architecture: .verticalSidebar,
                startAmbientMusic: true
            )
            let entry = try captureShellPNG(
                filename: "dark-vertical-sidebar-music-shield.png",
                in: outputDir,
                engine: engine,
                musicController: music,
                isDark: true,
                size: CGSize(width: 1180, height: 760)
            ) {
                EmptyView()
            }
            manifestEntries.append(entry)
        }

        // 2. light-vertical-sidebar-music-shield.png (1180x760 -> 2360x1520)
        do {
            let (engine, music) = makeVisualAuditEngineAndMusic(
                theme: .light,
                architecture: .verticalSidebar,
                startAmbientMusic: true
            )
            let entry = try captureShellPNG(
                filename: "light-vertical-sidebar-music-shield.png",
                in: outputDir,
                engine: engine,
                musicController: music,
                isDark: false,
                size: CGSize(width: 1180, height: 760)
            ) {
                EmptyView()
            }
            manifestEntries.append(entry)
        }

        // 3. dark-compact-top-floating-video.png (1180x760 -> 2360x1520)
        do {
            let (engine, music) = makeVisualAuditEngineAndMusic(
                theme: .dark,
                architecture: .compactTop,
                startAmbientMusic: false
            )
            let previewConfig = WKWebViewConfiguration()
            previewConfig.websiteDataStore = .nonPersistent()
            let previewWebView = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 180), configuration: previewConfig)
            previewWebView.loadHTMLString(
                """
                <!doctype html>
                <html><body style="margin:0;width:100vw;height:100vh;background:linear-gradient(135deg,#0f172a 0%,#1d4ed8 55%,#06b6d4 100%);display:flex;align-items:center;justify-content:center;font-family:-apple-system,sans-serif;color:#fff;">
                <div style="text-align:center;"><div style="font-size:15px;font-weight:600;">Sequoia Cinema Preview</div><div style="font-size:11px;opacity:0.8;margin-top:4px;">16:9 Floating Video Surface</div></div>
                </body></html>
                """,
                baseURL: nil
            )
            await drainMainRunLoop(milliseconds: 120)

            let syntheticSession = FloatingVideoSession(
                sourceTabID: engine.activeTabID,
                identity: .space(engine.activeSpaceID),
                documentGeneration: 1,
                sourceOrigin: "https://video.example.test",
                title: "Sequoia Floating Video Preview",
                isPlaying: true,
                isMuted: false,
                volume: 0.72,
                currentTime: 42,
                duration: 185,
                isLive: false,
                aspectRatio: 16.0 / 9.0,
                canControl: true
            )

            let entry = try captureShellPNG(
                filename: "dark-compact-top-floating-video.png",
                in: outputDir,
                engine: engine,
                musicController: music,
                isDark: true,
                size: CGSize(width: 1180, height: 760)
            ) {
                FloatingVideoOverlayView(
                    engine: engine,
                    session: syntheticSession,
                    webView: previewWebView,
                    isDark: true,
                    initialControlsVisible: true
                )
                .padding(.top, SequoiaLayoutMetrics.compactTopBarHeight)
            }
            previewWebView.stopLoading()
            previewWebView.removeFromSuperview()
            manifestEntries.append(entry)
        }

        // 4. light-classic-top.png (1180x760 -> 2360x1520)
        do {
            let (engine, music) = makeVisualAuditEngineAndMusic(
                theme: .light,
                architecture: .classicTop,
                startAmbientMusic: false
            )
            let entry = try captureShellPNG(
                filename: "light-classic-top.png",
                in: outputDir,
                engine: engine,
                musicController: music,
                isDark: false,
                size: CGSize(width: 1180, height: 760)
            ) {
                EmptyView()
            }
            manifestEntries.append(entry)
        }

        // 5. dark-music-popover.png (400x540 -> 800x1080)
        do {
            let (engine, music) = makeVisualAuditEngineAndMusic(
                theme: .dark,
                architecture: .verticalSidebar,
                startAmbientMusic: true
            )
            let view = MusicPlayerPopoverView(
                controller: music,
                settings: engine.settings,
                isDark: true,
                onClose: {}
            )
            .frame(width: 400, height: 540)
            let entry = try captureStandaloneViewPNG(
                view,
                filename: "dark-music-popover.png",
                in: outputDir,
                size: CGSize(width: 400, height: 540),
                isDark: true
            )
            manifestEntries.append(entry)
        }

        // 6. dark-shield-and-spaces-popovers.png (660x480 -> 1320x960)
        do {
            let (engine, _) = makeVisualAuditEngineAndMusic(
                theme: .dark,
                architecture: .verticalSidebar,
                startAmbientMusic: false
            )
            let shieldState = ActiveTabShieldState(
                host: "docs.example.test",
                isPrivate: false,
                globalEnabled: true,
                isSitePaused: false,
                blockerStatus: .active(ruleCount: 128, version: "1.0.0", usingFallback: false),
                isApplyingToCurrentTab: true
            )
            let ruleSummary = ContentBlockerRuleSummary(
                identifier: "local.sequoia.browser.content-blocker.default.9d141a28",
                version: "1.0.0",
                ruleCount: 128,
                sha256: "9d141a283fc53a970bd824019a4fe51f1e6f39551c4076fd454da4f26931f2da",
                usingFallback: false,
                compiledFromCache: true
            )
            let view = HStack(alignment: .top, spacing: 20) {
                ShieldPopoverView(
                    engine: engine,
                    isDark: true,
                    stateOverride: shieldState,
                    ruleSummaryOverride: ruleSummary
                )
                SpaceManagementPopoverView(
                    engine: engine,
                    isDark: true
                )
            }
            .padding(20)
            .frame(width: 660, height: 480, alignment: .center)
            .background(Color(hex: "#141519"))

            let entry = try captureStandaloneViewPNG(
                view,
                filename: "dark-shield-and-spaces-popovers.png",
                in: outputDir,
                size: CGSize(width: 660, height: 480),
                isDark: true
            )
            manifestEntries.append(entry)
        }

        // 7. dark-settings-complete.png (480x760 -> 960x1520)
        do {
            let (engine, _) = makeVisualAuditEngineAndMusic(
                theme: .dark,
                architecture: .verticalSidebar,
                startAmbientMusic: false
            )
            let view = BrowserSettingsSheetView(
                engine: engine,
                isDark: true,
                onDismiss: {}
            )
            .frame(width: 480, height: 760)
            let entry = try captureStandaloneViewPNG(
                view,
                filename: "dark-settings-complete.png",
                in: outputDir,
                size: CGSize(width: 480, height: 760),
                isDark: true
            )
            manifestEntries.append(entry)
        }

        // 8. dark-all-five-palettes.png (960x440 -> 1920x880)
        do {
            let entry = try captureStandaloneViewPNG(
                Phase6AllFivePalettesShowcaseView(),
                filename: "dark-all-five-palettes.png",
                in: outputDir,
                size: CGSize(width: 960, height: 440),
                isDark: true
            )
            manifestEntries.append(entry)
        }

        // 9. dark-floating-video-a91-corners.png (760x480 -> 1520x960) — A91 4-corner resize grip clearance audit
        do {
            let cornerSpecs: [(corner: FloatingVideoCorner, label: String, isLive: Bool, gradient: String)] = [
                (.bottomRight, "Bottom Right (Grip: Top-Left)", false, "linear-gradient(135deg,#0f172a,#1d4ed8)"),
                (.bottomLeft, "Bottom Left (Grip: Top-Right)", false, "linear-gradient(135deg,#1e1b4b,#7c3aed)"),
                (.topRight, "Top Right (Grip: Bottom-Left)", false, "linear-gradient(135deg,#042f2e,#0d9488)"),
                (.topLeft, "Top Left · LIVE (Grip: Bottom-Right)", true, "linear-gradient(135deg,#450a0a,#dc2626)"),
            ]

            var cellEngines: [BrowserEngine] = []
            var cellSessions: [FloatingVideoSession] = []
            var cellWebViews: [WKWebView] = []

            for spec in cornerSpecs {
                let (cellEngine, _) = makeVisualAuditEngineAndMusic(
                    theme: .dark,
                    architecture: .compactTop,
                    startAmbientMusic: false
                )
                cellEngine.updateFloatingVideoSettings { fv in
                    fv.preferredCorner = spec.corner
                    fv.preferredWidthPt = 280
                    fv.rememberSizeAndPosition = true
                }

                let config = WKWebViewConfiguration()
                config.websiteDataStore = .nonPersistent()
                let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 280, height: 158), configuration: config)
                webView.loadHTMLString(
                    """
                    <!doctype html>
                    <html><body style="margin:0;width:100vw;height:100vh;background:\(spec.gradient);display:flex;align-items:center;justify-content:center;font-family:-apple-system,sans-serif;color:#fff;">
                    <div style="font-size:12px;font-weight:600;opacity:0.9;">\(spec.corner.displayName)</div>
                    </body></html>
                    """,
                    baseURL: nil
                )

                let session = FloatingVideoSession(
                    sourceTabID: cellEngine.activeTabID,
                    identity: .space(cellEngine.activeSpaceID),
                    documentGeneration: 1,
                    sourceOrigin: "https://video.example.test",
                    title: spec.isLive ? "Live Broadcast Audit" : "Sequoia A91 Corner Audit",
                    isPlaying: true,
                    isMuted: false,
                    volume: 0.72,
                    currentTime: 42,
                    duration: spec.isLive ? nil : 185,
                    isLive: spec.isLive,
                    aspectRatio: 16.0 / 9.0,
                    canControl: true
                )
                cellEngines.append(cellEngine)
                cellSessions.append(session)
                cellWebViews.append(webView)
            }
            await drainMainRunLoop(milliseconds: 120)

            let gridView = VStack(spacing: 12) {
                HStack(spacing: 12) {
                    floatingCornerAuditCell(
                        title: cornerSpecs[0].label,
                        engine: cellEngines[0],
                        session: cellSessions[0],
                        webView: cellWebViews[0]
                    )
                    floatingCornerAuditCell(
                        title: cornerSpecs[1].label,
                        engine: cellEngines[1],
                        session: cellSessions[1],
                        webView: cellWebViews[1]
                    )
                }
                HStack(spacing: 12) {
                    floatingCornerAuditCell(
                        title: cornerSpecs[2].label,
                        engine: cellEngines[2],
                        session: cellSessions[2],
                        webView: cellWebViews[2]
                    )
                    floatingCornerAuditCell(
                        title: cornerSpecs[3].label,
                        engine: cellEngines[3],
                        session: cellSessions[3],
                        webView: cellWebViews[3]
                    )
                }
            }
            .padding(14)
            .frame(width: 760, height: 480)
            .background(Color(hex: "#111216"))

            let entry = try captureStandaloneViewPNG(
                gridView,
                filename: "dark-floating-video-a91-corners.png",
                in: outputDir,
                size: CGSize(width: 760, height: 480),
                isDark: true
            )
            for wv in cellWebViews {
                wv.stopLoading()
                wv.removeFromSuperview()
            }
            manifestEntries.append(entry)
        }

        XCTAssertEqual(manifestEntries.count, 9, "Expected all 9 Phase 6 Retina visual audit captures")

        let formatter = ISO8601DateFormatter()
        let manifest = Phase6CaptureManifest(
            generatedAt: formatter.string(from: Self.fixedAuditClockDate),
            scaleFactor: 2,
            artifacts: manifestEntries
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)
        let manifestURL = outputDir.appendingPathComponent("capture-manifest.json")
        try manifestData.write(to: manifestURL, options: [.atomic])
        XCTAssertTrue(FileManager.default.fileExists(atPath: manifestURL.path))
    }

    // MARK: - Helpers

    private func resolveFixtures() async throws -> FixtureEnvironment {
        if let existing = fixtures {
            try await existing.resetAll()
            return existing
        }
        let resolved = try await FixtureEnvironment.resolve()
        try await resolved.resetAll()
        self.fixtures = resolved
        return resolved
    }

    @ViewBuilder
    private func floatingCornerAuditCell(
        title: String,
        engine: BrowserEngine,
        session: FloatingVideoSession,
        webView: WKWebView
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color(hex: "#D4D4D8"))
                .lineLimit(1)

            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(hex: "#191B22"))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                    )

                FloatingVideoOverlayView(
                    engine: engine,
                    session: session,
                    webView: webView,
                    isDark: true,
                    initialControlsVisible: true
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func makeTrackedDatabase(at url: URL) throws -> BrowserDatabase {
        let db = try BrowserDatabase(databaseURL: url)
        trackedDatabases.append(db)
        return db
    }

    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SequoiaPhase6Tests", isDirectory: true)
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        temporaryDirectories.append(dir)
        return dir
    }

    private func makeOffscreenWebViewWindow() -> WebViewContainerView {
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
        self.testWindows.append(window)
        return container
    }

    private func makeDisposableEngine(
        spaces: [BrowserSpace],
        activeSpaceID: UUID,
        storage: BrowserStorageManaging = NoOpBrowserStorage(),
        contentBlocker: ContentBlockingManaging = NoOpContentBlocker(status: .disabled),
        settings: BrowserSettings = .default
    ) -> BrowserEngine {
        XCTAssertTrue(
            BrowserSpace.productionSeedIDs.isDisjoint(with: Set(spaces.map(\.id))),
            "Phase 6 tests must exclusively use disposable Space UUIDs"
        )
        for space in spaces where !disposableSpaceIDs.contains(space.id) {
            disposableSpaceIDs.append(space.id)
        }
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let tabStore = TabStore(spaces: spaces, activeSpaceID: activeSpaceID)
        let engine = BrowserEngine(
            runtime: runtime,
            tabStore: tabStore,
            registry: WebViewRegistry(runtime: runtime),
            urlResolver: URLResolver(),
            commandSearch: CommandSearchEngine(),
            storage: storage,
            contentBlocker: contentBlocker,
            settings: settings
        )
        activeEngines.append(engine)
        return engine
    }

    private func makeVisualAuditEngineAndMusic(
        theme: ThemePreference,
        architecture: TabArchitecture,
        startAmbientMusic: Bool
    ) -> (BrowserEngine, MusicController) {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        var settings = BrowserSettings.default
        settings.theme = theme
        settings.tabArchitecture = architecture
        settings.paletteID = .macosBlue
        let blocker = NoOpContentBlocker(status: .active(ruleCount: 128, version: "1.0.0", usingFallback: false))
        let engine = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: engID,
            storage: NoOpBrowserStorage(),
            contentBlocker: blocker,
            settings: settings
        )

        // Seed clean synthetic Start Page favorites and tabs (zero personal data).
        engine.updateFavoriteSlot(spaceID: engID, slotIndex: 0, title: "Docs", url: "https://docs.example.test/")
        engine.updateFavoriteSlot(spaceID: engID, slotIndex: 1, title: "Design", url: "https://design.example.test/")
        engine.updateFavoriteSlot(spaceID: engID, slotIndex: 2, title: "Notes", url: "https://notes.example.test/")
        _ = engine.openNewTab(
            in: .space(engID),
            url: URL(string: "https://swift.example.test/concurrency"),
            title: "Swift 6 Concurrency",
            activate: false,
            isPendingLazyLoad: true
        )
        _ = engine.openNewTab(
            in: .space(engID),
            url: URL(string: "https://webkit.example.test/architecture"),
            title: "WebKit Engine",
            activate: false,
            isPendingLazyLoad: true
        )

        let music = MusicController(
            runtime: engine.runtime,
            commandDispatcher: engine,
            enableSystemNowPlaying: false
        )
        if startAmbientMusic {
            music.selectAmbientPreset(index: 0)
        }
        trackedMusicControllers.append(music)
        return (engine, music)
    }

    private func captureShellPNG<ExtraOverlay: View>(
        filename: String,
        in directory: URL,
        engine: BrowserEngine,
        musicController: MusicController,
        isDark: Bool,
        size: CGSize,
        @ViewBuilder extraOverlay: @escaping () -> ExtraOverlay
    ) throws -> Phase6CaptureArtifactEntry {
        let state = Phase6ShellHostState()
        let rootView = Phase6ShellTestHostView(
            engine: engine,
            musicController: musicController,
            hostState: state,
            fixedClockDate: Self.fixedAuditClockDate,
            extraOverlay: extraOverlay
        )
        return try captureStandaloneViewPNG(
            rootView,
            filename: filename,
            in: directory,
            size: size,
            isDark: isDark
        )
    }

    private func captureStandaloneViewPNG<Content: View>(
        _ content: Content,
        filename: String,
        in directory: URL,
        size: CGSize,
        isDark: Bool
    ) throws -> Phase6CaptureArtifactEntry {
        let hostingView = NSHostingView(
            rootView: content.preferredColorScheme(isDark ? .dark : .light)
        )
        hostingView.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        window.backgroundColor = NSColor(hex: isDark ? "#141519" : "#F5F5F7")
        window.contentView = hostingView
        window.setFrame(NSRect(x: -4000, y: -4000, width: size.width, height: size.height), display: true)
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hostingView.layoutSubtreeIfNeeded()
        defer {
            window.contentView = nil
            window.close()
        }

        let targetURL = directory.appendingPathComponent(filename)
        let (rep, pngData) = try renderAndWriteRetinaPNG(of: hostingView, size: size, to: targetURL)
        let expectedWidth = Int(size.width) * 2
        let expectedHeight = Int(size.height) * 2
        let (ihdrWidth, ihdrHeight) = try verifyRetinaPNGArtifact(
            at: targetURL,
            expectedPixelWidth: expectedWidth,
            expectedPixelHeight: expectedHeight
        )
        let distinctColors = countDistinctSampledColors(in: rep)
        XCTAssertGreaterThan(
            distinctColors,
            10,
            "Captured PNG \(filename) appears blank or uniform (distinctColors=\(distinctColors))"
        )
        return Phase6CaptureArtifactEntry(
            filename: filename,
            pixelWidth: ihdrWidth,
            pixelHeight: ihdrHeight,
            byteCount: pngData.count,
            distinctSampledColors: distinctColors
        )
    }

    private func renderAndWriteRetinaPNG(
        of view: NSView,
        size: CGSize,
        to url: URL
    ) throws -> (NSBitmapImageRep, Data) {
        view.layoutSubtreeIfNeeded()
        let scale = 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width) * scale,
            pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            XCTFail("Failed to allocate 2x NSBitmapImageRep for \(url.lastPathComponent)")
            throw NSError(domain: "Phase6Capture", code: 1)
        }
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to encode PNG data for \(url.lastPathComponent)")
            throw NSError(domain: "Phase6Capture", code: 2)
        }
        try pngData.write(to: url, options: .atomic)
        return (rep, pngData)
    }

    private func verifyRetinaPNGArtifact(
        at url: URL,
        expectedPixelWidth: Int,
        expectedPixelHeight: Int
    ) throws -> (width: Int, height: Int) {
        let data = try Data(contentsOf: url)
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        XCTAssertGreaterThan(data.count, 1_024, "PNG artifact unexpectedly small: \(url.lastPathComponent)")
        XCTAssertEqual(Array(data.prefix(8)), pngSignature, "Invalid PNG magic bytes: \(url.lastPathComponent)")

        func readBigEndianUInt32(at offset: Int) -> Int {
            let b0 = Int(data[offset]) << 24
            let b1 = Int(data[offset + 1]) << 16
            let b2 = Int(data[offset + 2]) << 8
            let b3 = Int(data[offset + 3])
            return b0 | b1 | b2 | b3
        }

        let width = readBigEndianUInt32(at: 16)
        let height = readBigEndianUInt32(at: 20)
        XCTAssertEqual(width, expectedPixelWidth, "Unexpected PNG pixel width for \(url.lastPathComponent)")
        XCTAssertEqual(height, expectedPixelHeight, "Unexpected PNG pixel height for \(url.lastPathComponent)")
        return (width, height)
    }

    private func countDistinctSampledColors(in rep: NSBitmapImageRep) -> Int {
        let w = rep.pixelsWide
        let h = rep.pixelsHigh
        guard w > 0, h > 0 else { return 0 }
        let stepX = max(1, w / 40)
        let stepY = max(1, h / 40)
        var seen: Set<UInt32> = []
        for y in stride(from: 0, to: h, by: stepY) {
            for x in stride(from: 0, to: w, by: stepX) {
                var pixel = [Int](repeating: 0, count: 4)
                rep.getPixel(&pixel, atX: x, y: y)
                let packed = (UInt32(pixel[0] & 0xFF) << 16)
                    | (UInt32(pixel[1] & 0xFF) << 8)
                    | UInt32(pixel[2] & 0xFF)
                seen.insert(packed)
            }
        }
        return seen.count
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
                CATransaction.flush()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
