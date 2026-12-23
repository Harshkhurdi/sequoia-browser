import Foundation
import XCTest
@testable import SequoiaBrowser

final class CommandSearchEngineTests: XCTestCase {
    private let engine = CommandSearchEngine()
    private let spaceA = BrowserSpace.engineeringID
    private let spaceB = BrowserSpace.designID

    func testFuzzyScoreHandlesUnicodeDiacriticsCJKAndLongPatterns() {
        // Case & diacritic folding
        XCTAssertEqual(engine.fuzzyScore(query: "cafes", target: "cafés"), 100)
        XCTAssertEqual(engine.fuzzyScore(query: "CAFÉS", target: "Best Cafes in Paris"), 75)
        XCTAssertEqual(engine.fuzzyScore(query: "sequoia", target: "Sequoia Browser"), 85)

        // CJK & emoji safety
        XCTAssertEqual(engine.fuzzyScore(query: "東京", target: "東京タワー案内"), 85)
        XCTAssertGreaterThan(engine.fuzzyScore(query: "🚀", target: "Launch 🚀 Checklist"), 0)

        // Ranking hierarchy: exact > prefix > word-boundary > substring > ordered subsequence > non-match
        let exact = engine.fuzzyScore(query: "webkit", target: "webkit")
        let prefix = engine.fuzzyScore(query: "webkit", target: "webkit documentation")
        let wordBoundary = engine.fuzzyScore(query: "webkit", target: "apple webkit guide")
        let substring = engine.fuzzyScore(query: "webkit", target: "mywebkitengine")
        let subsequence = engine.fuzzyScore(query: "wkvw", target: "WKWebView")
        let miss = engine.fuzzyScore(query: "xyz", target: "WKWebView")

        XCTAssertEqual(exact, 100)
        XCTAssertEqual(prefix, 85)
        XCTAssertEqual(wordBoundary, 75)
        XCTAssertEqual(substring, 65)
        XCTAssertGreaterThan(subsequence, 0)
        XCTAssertLessThan(subsequence, substring)
        XCTAssertEqual(miss, 0)

        // Long pattern (> 32 chars; no Bitap 32-char cap)
        let longQuery = "a-very-long-command-search-pattern-exceeding-32-characters"
        XCTAssertEqual(engine.fuzzyScore(query: longQuery, target: longQuery), 100)
    }

    func testOpenTabPrecedenceAndExactURLDeduplication() {
        let sharedURL = "https://docs.swift.org/swift-book"
        let favOnlyURL = "https://webkit.org/blog"
        let bookmarkOnlyURL = "https://example.org/handbook"

        let openTab = BrowserTab(
            identity: .space(spaceA),
            title: "Swift Documentation",
            url: URL(string: sharedURL)!
        )
        let favorites = [
            FavoriteSlot(slotIndex: 0, spaceID: spaceA, title: "Swift Docs Fav", url: sharedURL),
            FavoriteSlot(slotIndex: 1, spaceID: spaceA, title: "WebKit Blog Fav", url: favOnlyURL),
            FavoriteSlot(slotIndex: 2, spaceID: spaceA, title: "", url: nil),
        ]
        let bookmarks = [
            BookmarkRecord(id: 1, spaceID: spaceA, title: "Swift Docs Bookmark", url: sharedURL),
            BookmarkRecord(id: 2, spaceID: spaceA, title: "WebKit Blog Bookmark", url: favOnlyURL),
            BookmarkRecord(id: 3, spaceID: spaceA, title: "Example Handbook", url: bookmarkOnlyURL),
        ]
        let history = [
            HistoryRecord(id: 10, spaceID: spaceA, url: sharedURL, title: "Swift Docs History"),
            HistoryRecord(id: 11, spaceID: spaceA, url: bookmarkOnlyURL, title: "Example Handbook History"),
            HistoryRecord(id: 12, spaceID: spaceA, url: "https://example.org/swift-notes", title: "Swift Notes"),
        ]

        let results = engine.search(
            query: "swift",
            openTabs: [openTab],
            favorites: favorites,
            bookmarks: bookmarks,
            history: history,
            activeIdentity: .space(spaceA),
            openInNewTab: false,
            searchConfig: .default
        )

        // Open tab matching `sharedURL` must appear, and NO favorite/bookmark/history duplicate for `sharedURL`.
        let sharedMatches = results.filter { $0.url == sharedURL }
        XCTAssertEqual(sharedMatches.count, 1)
        XCTAssertEqual(sharedMatches.first?.kind, .openTab)
        XCTAssertEqual(sharedMatches.first?.tabID, openTab.id)

        // Open tab ranks ahead of history item matching the same term.
        let openTabIndex = results.firstIndex(where: { $0.kind == .openTab })!
        let historyIndex = results.firstIndex(where: { $0.kind == .history })!
        XCTAssertLessThan(openTabIndex, historyIndex)

        // Favorite deduplicates identical bookmark for `favOnlyURL`.
        let webkitResults = engine.search(
            query: "webkit",
            openTabs: [openTab],
            favorites: favorites,
            bookmarks: bookmarks,
            history: history,
            activeIdentity: .space(spaceA),
            openInNewTab: false,
            searchConfig: .default
        )
        let favMatches = webkitResults.filter { $0.url == favOnlyURL }
        XCTAssertEqual(favMatches.count, 1)
        XCTAssertEqual(favMatches.first?.kind, .favorite)

        // Bookmark deduplicates identical history for `bookmarkOnlyURL`.
        let handbookResults = engine.search(
            query: "handbook",
            openTabs: [openTab],
            favorites: favorites,
            bookmarks: bookmarks,
            history: history,
            activeIdentity: .space(spaceA),
            openInNewTab: false,
            searchConfig: .default
        )
        let bookmarkMatches = handbookResults.filter { $0.url == bookmarkOnlyURL }
        XCTAssertEqual(bookmarkMatches.count, 1)
        XCTAssertEqual(bookmarkMatches.first?.kind, .bookmark)
    }

    func testSpaceIsolationNeverLeaksOtherSpaceTabsFavoritesBookmarksOrHistory() {
        let spaceATab = BrowserTab(
            identity: .space(spaceA),
            title: "Alpha Engineering",
            url: URL(string: "https://example.org/alpha")!
        )
        let spaceBTab = BrowserTab(
            identity: .space(spaceB),
            title: "Alpha Design Secret",
            url: URL(string: "https://example.org/design-alpha")!
        )
        let spaceBFav = FavoriteSlot(
            slotIndex: 0,
            spaceID: spaceB,
            title: "Alpha Design Fav",
            url: "https://example.org/design-fav"
        )
        let spaceBBookmark = BookmarkRecord(
            id: 20,
            spaceID: spaceB,
            title: "Alpha Design Bookmark",
            url: "https://example.org/design-bookmark"
        )
        let spaceBHistory = HistoryRecord(
            id: 21,
            spaceID: spaceB,
            url: "https://example.org/design-history",
            title: "Alpha Design History"
        )

        let results = engine.search(
            query: "alpha",
            openTabs: [spaceATab, spaceBTab],
            favorites: [spaceBFav],
            bookmarks: [spaceBBookmark],
            history: [spaceBHistory],
            activeIdentity: .space(spaceA),
            openInNewTab: false,
            searchConfig: .default
        )

        XCTAssertTrue(results.contains(where: { $0.tabID == spaceATab.id }))
        XCTAssertFalse(results.contains(where: { $0.tabID == spaceBTab.id }))
        XCTAssertFalse(results.contains(where: { $0.url?.contains("design-") == true }))
    }

    func testPrivateSessionExcludesAllPersistentNormalProfileSources() {
        let privateSessionID = UUID()
        let otherPrivateSessionID = UUID()

        let normalTab = BrowserTab(
            identity: .space(spaceA),
            title: "Normal Marker Tab",
            url: URL(string: "https://example.org/normal-marker")!
        )
        let activePrivateTab = BrowserTab(
            identity: .privateSession(privateSessionID),
            title: "Private Marker Tab",
            url: URL(string: "https://example.org/private-marker")!
        )
        let otherPrivateTab = BrowserTab(
            identity: .privateSession(otherPrivateSessionID),
            title: "Other Private Marker",
            url: URL(string: "https://example.org/other-private")!
        )
        let normalFav = FavoriteSlot(
            slotIndex: 0,
            spaceID: spaceA,
            title: "Marker Favorite",
            url: "https://example.org/fav-marker"
        )
        let normalBookmark = BookmarkRecord(
            id: 30,
            spaceID: spaceA,
            title: "Marker Bookmark",
            url: "https://example.org/bm-marker"
        )
        let normalHistory = HistoryRecord(
            id: 31,
            spaceID: spaceA,
            url: "https://example.org/hist-marker",
            title: "Marker History"
        )

        let results = engine.search(
            query: "marker",
            openTabs: [normalTab, activePrivateTab, otherPrivateTab],
            favorites: [normalFav],
            bookmarks: [normalBookmark],
            history: [normalHistory],
            activeIdentity: .privateSession(privateSessionID),
            openInNewTab: false,
            searchConfig: .default
        )

        XCTAssertTrue(results.contains(where: { $0.kind == .openTab && $0.tabID == activePrivateTab.id }))
        XCTAssertFalse(results.contains(where: { $0.tabID == normalTab.id }))
        XCTAssertFalse(results.contains(where: { $0.tabID == otherPrivateTab.id }))
        XCTAssertFalse(results.contains(where: { $0.kind == .favorite }))
        XCTAssertFalse(results.contains(where: { $0.kind == .bookmark }))
        XCTAssertFalse(results.contains(where: { $0.kind == .history }))
    }

    func testDisallowedSchemesAndMalformedExplicitURLsProduceNoDirectNavigateOrSearchRow() {
        for badInput in ["javascript:alert(1)", "file:///tmp/test", "https://", "https://user:pass@example.org"] {
            let results = engine.search(
                query: badInput,
                openTabs: [],
                favorites: [],
                bookmarks: [],
                history: [],
                activeIdentity: .space(spaceA),
                openInNewTab: false,
                searchConfig: .default
            )
            XCTAssertFalse(
                results.contains(where: { $0.kind == .navigate }),
                "Rejected input '\(badInput)' must not produce a direct navigate/search item"
            )
        }
    }

    func testOpenInNewTabLabelsAndQuickActionsMatch() {
        let domainResults = engine.search(
            query: "docs.swift.org",
            openTabs: [],
            favorites: [],
            bookmarks: [],
            history: [],
            activeIdentity: .space(spaceA),
            openInNewTab: true,
            searchConfig: .default
        )
        XCTAssertEqual(domainResults.first?.kind, .navigate)
        XCTAssertEqual(domainResults.first?.title, "Open docs.swift.org in New Tab")
        XCTAssertEqual(domainResults.first?.subtitle, "https://docs.swift.org")

        let searchResults = engine.search(
            query: "swiftui vibrancy",
            openTabs: [],
            favorites: [],
            bookmarks: [],
            history: [],
            activeIdentity: .space(spaceA),
            openInNewTab: true,
            searchConfig: .default
        )
        XCTAssertEqual(searchResults.first?.kind, .navigate)
        XCTAssertEqual(searchResults.first?.title, "Search DuckDuckGo for \"swiftui vibrancy\" in New Tab")

        let sidebarAction = engine.search(
            query: "sidebar",
            openTabs: [],
            favorites: [],
            bookmarks: [],
            history: [],
            activeIdentity: .space(spaceA),
            openInNewTab: false,
            searchConfig: .default
        )
        XCTAssertTrue(sidebarAction.contains(where: { $0.kind == .action && $0.actionID == .toggleSidebar }))

        let themeAction = engine.search(
            query: "theme",
            openTabs: [],
            favorites: [],
            bookmarks: [],
            history: [],
            activeIdentity: .space(spaceA),
            openInNewTab: false,
            searchConfig: .default
        )
        XCTAssertTrue(themeAction.contains(where: { $0.kind == .action && $0.actionID == .toggleTheme }))

        let layoutAction = engine.search(
            query: "layout",
            openTabs: [],
            favorites: [],
            bookmarks: [],
            history: [],
            activeIdentity: .space(spaceA),
            openInNewTab: false,
            searchConfig: .default
        )
        XCTAssertTrue(layoutAction.contains(where: { $0.kind == .action && $0.actionID == .switchLayout }))
    }

    @MainActor
    func testBrowserEnginePhase2FavoritesCommandSearchAndSettingsHelpers() {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let browser = BrowserEngine(runtime: runtime)

        // Starts with 6 clean empty slots (no demo URLs).
        XCTAssertEqual(browser.activeSpaceFavorites.count, 6)
        XCTAssertTrue(browser.activeSpaceFavorites.allSatisfy(\.isEmpty))

        var settingsCallbacks = 0
        var favoritesCallbacks = 0
        browser.onSettingsChanged = { _ in settingsCallbacks += 1 }
        browser.onFavoritesChanged = { _, _ in favoritesCallbacks += 1 }

        // Updating a slot with a valid URL persists normalized HTTPS URL; disallowed scheme is rejected.
        browser.updateFavoriteSlot(slotIndex: 0, title: "Swift Docs", url: "docs.swift.org")
        XCTAssertEqual(browser.activeSpaceFavorites[0].url, "https://docs.swift.org")
        XCTAssertEqual(browser.activeSpaceFavorites[0].title, "Swift Docs")
        XCTAssertEqual(favoritesCallbacks, 1)

        browser.updateFavoriteSlot(slotIndex: 1, title: "Bad", url: "javascript:alert(1)")
        XCTAssertTrue(browser.activeSpaceFavorites[1].isEmpty)
        XCTAssertEqual(browser.lastRejectionNotice, .disallowedScheme("javascript"))

        let cmdResults = browser.searchCommands(query: "Swift Docs", openInNewTab: false)
        XCTAssertTrue(cmdResults.contains(where: { $0.kind == .favorite && $0.url == "https://docs.swift.org" }))

        browser.clearFavoriteSlot(slotIndex: 0)
        XCTAssertTrue(browser.activeSpaceFavorites[0].isEmpty)

        // Settings helpers
        browser.toggleTabPosition()
        XCTAssertEqual(browser.settings.tabArchitecture, .compactTop)
        browser.setTabArchitecture(.classicTop)
        XCTAssertEqual(browser.settings.preferredTopLayout, .classicTop)
        browser.toggleSidebarCollapsed()
        XCTAssertEqual(browser.settings.tabArchitecture, .verticalSidebar)
        XCTAssertFalse(browser.settings.sidebarCollapsed)
        browser.toggleSidebarCollapsed()
        XCTAssertTrue(browser.settings.sidebarCollapsed)
        browser.cycleTabArchitecture()
        XCTAssertEqual(browser.settings.tabArchitecture, .compactTop)
        browser.toggleTheme()
        XCTAssertEqual(browser.settings.theme, .light)
        XCTAssertEqual(settingsCallbacks, 6)
    }

    func testCommandSearchLatencyUnder10msPerQueryOver500Items() {
        let tabs = (0..<50).map { idx in
            BrowserTab(
                identity: .space(spaceA),
                title: "Engineering Tab \(idx) — Swift Concurrency",
                url: URL(string: "https://example.org/tabs/\(idx)")!
            )
        }
        let favorites = (0..<6).map { idx in
            FavoriteSlot(
                slotIndex: idx,
                spaceID: spaceA,
                title: "Favorite Slot \(idx)",
                url: "https://example.org/fav/\(idx)"
            )
        }
        let bookmarks = (0..<144).map { idx in
            BookmarkRecord(
                id: Int64(idx + 1),
                spaceID: spaceA,
                title: "Bookmark \(idx) Architecture Guide Café",
                url: "https://example.org/bookmarks/\(idx)"
            )
        }
        let history = (0..<300).map { idx in
            HistoryRecord(
                id: Int64(idx + 1000),
                spaceID: spaceA,
                url: "https://example.org/history/\(idx)?q=webkit",
                title: "History Entry \(idx) WebKit Performance"
            )
        }

        let queries = [
            "swift",
            "cafe",
            "webkit perf",
            "guide",
            "bookmark 120",
            "sidebar",
            "example.org/tabs/42",
            "history 250",
            "layout",
            "architecture",
        ]

        let start = CFAbsoluteTimeGetCurrent()
        for iteration in 0..<100 {
            let q = queries[iteration % queries.count]
            let results = engine.search(
                query: q,
                openTabs: tabs,
                favorites: favorites,
                bookmarks: bookmarks,
                history: history,
                activeIdentity: .space(spaceA),
                openInNewTab: false,
                searchConfig: .default
            )
            XCTAssertLessThanOrEqual(results.count, CommandSearchEngine.maxResultCount)
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1_000.0
        let avgMs = elapsedMs / 100.0
        XCTAssertLessThan(avgMs, 10.0, "Expected < 10ms average per query over 500 items, observed \(avgMs)ms")
    }

    func testA75ASCIIAndUnicodeDiacriticInsensitiveParity() {
        // Verify fast ASCII/Latin-1 UTF-8 path and Unicode fallback deliver identical diacritic-insensitive parity.
        let pairs: [(String, String, Double)] = [
            ("cafes", "cafés", 100),
            ("cafés", "cafes", 100),
            ("naive", "naïve", 100),
            ("uber", "Über", 100),
            ("resume", "résumé", 100),
            ("resume", "Résumé Template", 85),
            ("cafe", "Paris Café Guide", 75),
            ("東京", "東京スカイツリー", 85),
            ("🚀", "Release 🚀 Notes", 75),
        ]
        for (query, target, expected) in pairs {
            XCTAssertEqual(
                engine.fuzzyScore(query: query, target: target),
                expected,
                "Expected exact parity score \(expected) for query '\(query)' against '\(target)'"
            )
        }
    }
}
