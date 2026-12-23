import Foundation
import XCTest
@testable import SequoiaBrowser

@MainActor
final class TabStoreTests: XCTestCase {
    func testDefaultSeedSpacesPreserveDeterministicUUIDs() {
        let store = TabStore()
        XCTAssertEqual(store.spaces.map(\.id), [
            BrowserSpace.engineeringID,
            BrowserSpace.designID,
            BrowserSpace.readingID,
        ])
        XCTAssertEqual(store.spaces.map(\.name), ["Engineering", "Design", "Reading"])
        XCTAssertEqual(store.activeSpaceID, BrowserSpace.engineeringID)
        XCTAssertEqual(store.activeVisibleTabs.count, 1)
        XCTAssertTrue(store.activeTab.isStartPage)
    }

    func testClosingActiveTabSelectsNeighborAndClosingFinalTabSpawnsStartPage() {
        let store = TabStore()
        let tab1 = store.activeTab
        let tab2 = store.openNewTab(url: URL(string: "https://example.org/two")!, title: "Two")
        let tab3 = store.openNewTab(url: URL(string: "https://example.org/three")!, title: "Three")

        // Select middle tab and close it -> neighbor at same index (`tab3`) becomes active.
        store.selectTab(id: tab2.id)
        let resMiddle = store.closeTab(id: tab2.id)
        XCTAssertEqual(resMiddle?.closedTab.id, tab2.id)
        XCTAssertEqual(store.activeTabID, tab3.id)
        XCTAssertNil(resMiddle?.spawnedStartPageTab)

        // Close last tab in list (`tab3`) -> neighbor at `remaining.count - 1` (`tab1`) becomes active.
        let resEnd = store.closeTab(id: tab3.id)
        XCTAssertEqual(resEnd?.closedTab.id, tab3.id)
        XCTAssertEqual(store.activeTabID, tab1.id)

        // Close the final remaining tab -> automatically spawns a fresh Start Page tab.
        let resFinal = store.closeTab(id: tab1.id)
        XCTAssertEqual(resFinal?.closedTab.id, tab1.id)
        XCTAssertNotNil(resFinal?.spawnedStartPageTab)
        XCTAssertEqual(store.activeVisibleTabs.count, 1)
        XCTAssertTrue(store.activeTab.isStartPage)
        XCTAssertNotEqual(store.activeTabID, tab1.id)
    }

    func testClosedTabStackIsStrictlyBoundedTo25PerSpace() {
        let store = TabStore()
        let spaceID = BrowserSpace.engineeringID

        for index in 1...30 {
            let tab = store.openNewTab(
                in: .space(spaceID),
                url: URL(string: "https://example.org/page/\(index)")!,
                title: "Page \(index)"
            )
            store.closeTab(id: tab.id)
        }

        let closed = store.closedTabs(inSpace: spaceID)
        XCTAssertEqual(closed.count, TabStore.maxClosedTabsPerSpace)
        XCTAssertEqual(closed.first?.title, "Page 6", "Oldest entries beyond 25 must be evicted")
        XCTAssertEqual(closed.last?.title, "Page 30")

        // Reopen pops LIFO
        let reopened = store.reopenLastClosedTab(in: spaceID)
        XCTAssertEqual(reopened?.title, "Page 30")
        XCTAssertEqual(reopened?.url, URL(string: "https://example.org/page/30")!)
        XCTAssertEqual(store.closedTabs(inSpace: spaceID).count, 24)
    }

    func testPinningGroupsPinnedAheadOfUnpinnedAndReorderRespectsPinBoundary() {
        let store = TabStore()
        let startTab = store.activeTab
        let docsTab = store.openNewTab(url: URL(string: "https://docs.swift.org")!, title: "Swift Docs")
        let repoTab = store.openNewTab(url: URL(string: "https://github.com/Harshkhurdi/browser-")!, title: "Repo")
        let issueTab = store.openNewTab(url: URL(string: "https://example.org/issues")!, title: "Issues")

        // Pin `repoTab` first (moves to index 0), then `docsTab` (appends after existing pinned `repoTab`),
        // matching `togglePinInList` (`[...pinned, ...unpinned]`).
        store.togglePin(tabID: repoTab.id)
        store.togglePin(tabID: docsTab.id)

        let visibleAfterPin = store.activeVisibleTabs
        let firstUnpinnedIndex = visibleAfterPin.firstIndex(where: { !$0.isPinned })!
        XCTAssertEqual(firstUnpinnedIndex, 2)
        XCTAssertEqual(visibleAfterPin[0].id, repoTab.id)
        XCTAssertEqual(visibleAfterPin[1].id, docsTab.id)
        XCTAssertEqual(visibleAfterPin[2].id, startTab.id)
        XCTAssertEqual(visibleAfterPin[3].id, issueTab.id)
        // A12: Local `togglePin` must NOT silently create cross-Space `GlobalPin`s.
        XCTAssertTrue(store.globalPins.isEmpty)
        XCTAssertNil(visibleAfterPin[0].pinID)
        XCTAssertNil(visibleAfterPin[1].pinID)

        // Reorder within pinned group succeeds.
        XCTAssertTrue(store.reorderTab(sourceID: docsTab.id, targetID: repoTab.id))
        XCTAssertEqual(store.activeVisibleTabs[0].id, docsTab.id)
        XCTAssertEqual(store.activeVisibleTabs[1].id, repoTab.id)

        // Reorder within unpinned group succeeds.
        XCTAssertTrue(store.reorderTab(sourceID: issueTab.id, targetID: startTab.id))
        let unpinned = store.activeVisibleTabs.filter { !$0.isPinned }
        XCTAssertEqual(unpinned.map(\.id), [issueTab.id, startTab.id])

        // Reordering across pinned/unpinned boundary is safely ignored.
        let snapshotBefore = store.activeVisibleTabs.map(\.id)
        XCTAssertFalse(store.reorderTab(sourceID: issueTab.id, targetID: docsTab.id))
        XCTAssertFalse(store.reorderTab(sourceID: docsTab.id, targetID: startTab.id))
        XCTAssertEqual(store.activeVisibleTabs.map(\.id), snapshotBefore)

        // Unpinning `docsTab` moves it to the unpinned group while keeping remaining pinned tabs ahead.
        store.togglePin(tabID: docsTab.id)
        let afterUnpin = store.activeVisibleTabs
        XCTAssertEqual(afterUnpin[0].id, repoTab.id)
        XCTAssertTrue(afterUnpin[0].isPinned)
        XCTAssertEqual(afterUnpin.dropFirst().map(\.id), [docsTab.id, issueTab.id, startTab.id])
        XCTAssertTrue(afterUnpin.dropFirst().allSatisfy { !$0.isPinned })
    }

    func testReorderingAcrossSpacesIsRejected() {
        let store = TabStore()
        let engTab = store.openNewTab(
            in: .space(BrowserSpace.engineeringID),
            url: URL(string: "https://example.org/eng")!
        )
        let designTab = store.openNewTab(
            in: .space(BrowserSpace.designID),
            url: URL(string: "https://example.org/design")!
        )

        XCTAssertFalse(store.reorderTab(sourceID: engTab.id, targetID: designTab.id))
    }

    func testNumberKeysAndCyclingSelectVisibleTabsAccurately() {
        let store = TabStore()
        let t1 = store.activeTab
        let t2 = store.openNewTab(url: URL(string: "https://example.org/2")!)
        let t3 = store.openNewTab(url: URL(string: "https://example.org/3")!)
        let t4 = store.openNewTab(url: URL(string: "https://example.org/4")!)

        // Cmd+1..4 select 1-based index
        store.selectTabAtNumberKey(1)
        XCTAssertEqual(store.activeTabID, t1.id)
        store.selectTabAtNumberKey(3)
        XCTAssertEqual(store.activeTabID, t3.id)

        // Cmd+8 out of bounds -> no-op
        XCTAssertNil(store.selectTabAtNumberKey(8))
        XCTAssertEqual(store.activeTabID, t3.id)

        // Cmd+9 ALWAYS jumps to the last visible tab
        store.selectTabAtNumberKey(9)
        XCTAssertEqual(store.activeTabID, t4.id)

        // Next wraps from last -> first; previous wraps from first -> last
        store.selectNextTab()
        XCTAssertEqual(store.activeTabID, t1.id)
        store.selectPreviousTab()
        XCTAssertEqual(store.activeTabID, t4.id)
        store.selectPreviousTab()
        XCTAssertEqual(store.activeTabID, t3.id)
        store.selectTabAtNumberKey(2)
        XCTAssertEqual(store.activeTabID, t2.id)
    }

    func testSpaceSwitchingRecallsSelectedTabAndCreatesStartPageIfEmpty() {
        let store = TabStore()
        let engSecond = store.openNewTab(
            in: .space(BrowserSpace.engineeringID),
            url: URL(string: "https://example.org/eng-second")!
        )
        XCTAssertEqual(store.activeTabID, engSecond.id)

        // Switching to Design (which starts empty) spawns a Start Page tab.
        let designInitial = store.selectSpace(id: BrowserSpace.designID)
        XCTAssertNotNil(designInitial)
        XCTAssertEqual(store.activeSpaceID, BrowserSpace.designID)
        XCTAssertTrue(store.activeTab.isStartPage)

        let designWork = store.openNewTab(
            in: .space(BrowserSpace.designID),
            url: URL(string: "https://example.org/design-work")!
        )

        // Switching back to Engineering remembers `engSecond`.
        store.selectSpace(id: BrowserSpace.engineeringID)
        XCTAssertEqual(store.activeTabID, engSecond.id)

        // Switching back to Design remembers `designWork`.
        store.selectSpace(id: BrowserSpace.designID)
        XCTAssertEqual(store.activeTabID, designWork.id)
    }

    func testPrivateTabsAreExcludedFromClosedStackPinsAndSelectedSpaceTabs() {
        let store = TabStore()
        let normalTab = store.activeTab
        let sessionID = UUID()

        let privateTab = store.openNewTab(
            in: .privateSession(sessionID),
            url: URL(string: "https://example.org/private-marker")!,
            title: "Private Page",
            activate: true,
            isPinned: true
        )

        // Private tabs can never be pinned or added to globalPins.
        XCTAssertFalse(privateTab.isPinned)
        XCTAssertNil(privateTab.pinID)
        XCTAssertNil(store.togglePin(tabID: privateTab.id))
        XCTAssertTrue(store.globalPins.isEmpty)
        XCTAssertEqual(store.selectedTabBySpace[BrowserSpace.engineeringID], normalTab.id)

        // Closing the final private tab returns emptiedPrivateSessionID, never records in closedTabsBySpace,
        // and restores active normal Space tab.
        let closeResult = store.closeTab(id: privateTab.id)
        XCTAssertEqual(closeResult?.emptiedPrivateSessionID, sessionID)
        XCTAssertTrue(store.closedTabsBySpace.values.allSatisfy(\.isEmpty))
        XCTAssertEqual(store.activeTabID, normalTab.id)
    }

    func testDuplicateTabAndToggleMute() {
        let store = TabStore()
        let original = store.openNewTab(
            url: URL(string: "https://example.org/watch")!,
            title: "Watch"
        )
        let duplicate = store.duplicateTab(id: original.id)
        XCTAssertNotNil(duplicate)
        XCTAssertNotEqual(duplicate?.id, original.id)
        XCTAssertEqual(duplicate?.url, original.url)
        XCTAssertEqual(duplicate?.identity, original.identity)

        // A28: Public WKWebView has no per-tab audio mute prior to Phase 5; stays honestly false.
        let muteResult = store.toggleMute(tabID: original.id)
        XCTAssertEqual(muteResult?.isMuted, false)
    }

    func testPrivateSessionNewTabDefaultsToSamePrivateSessionAndReachabilityControls() {
        let store = TabStore(spaces: BrowserSpace.makeDisposableTestSeeds())
        let normalTab = store.activeTab
        let sessionID = UUID()

        // Open first private tab
        let firstPrivate = store.openNewTab(
            in: .privateSession(sessionID),
            url: URL(string: "http://127.0.0.1:1/priv-1")!,
            activate: true
        )
        XCTAssertTrue(store.hasActivePrivateSession)
        XCTAssertEqual(store.activePrivateSessionID, sessionID)
        XCTAssertEqual(store.privateTabCount, 1)

        // A08: `openNewTab()` without explicit identity while inside a private session stays in that SAME private session!
        let secondPrivate = store.openNewTab(activate: true)
        XCTAssertEqual(secondPrivate.identity, .privateSession(sessionID))
        XCTAssertEqual(store.privateTabCount, 2)

        // A09: Reopen closed tab is unavailable while viewing a private session.
        XCTAssertFalse(store.canReopenClosedTab())
        XCTAssertNil(store.reopenLastClosedTab())

        // Switching to normal Space keeps private session reachable via `switchToActivePrivateSession()`.
        store.selectTab(id: normalTab.id)
        XCTAssertFalse(store.activeTab.isPrivate)
        XCTAssertTrue(store.hasActivePrivateSession)
        let returned = store.switchToActivePrivateSession()
        XCTAssertEqual(returned?.identity, .privateSession(sessionID))
        XCTAssertEqual(returned?.id, secondPrivate.id)

        // Closing the private session removes all private tabs and returns to normal Space.
        let removed = store.closePrivateSession()
        XCTAssertEqual(Set(removed.map(\.id)), [firstPrivate.id, secondPrivate.id])
        XCTAssertFalse(store.hasActivePrivateSession)
        XCTAssertEqual(store.privateTabCount, 0)
        XCTAssertEqual(store.activeTabID, normalTab.id)
    }

    func testExplicitSharedPinSyncsLazyMirrorsAcrossSpacesAndUnshareCleansUp() {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let store = TabStore(spaces: spaces)
        let engSpace = spaces[0].id
        let designSpace = spaces[1].id
        let readingSpace = spaces[2].id

        let docsTab = store.openNewTab(
            in: .space(engSpace),
            url: URL(string: "https://docs.swift.org")!,
            title: "Swift Docs"
        )
        let authTab = store.openNewTab(
            in: .space(engSpace),
            url: URL(string: "https://example.org/oauth/callback?code=secret123")!,
            title: "OAuth Callback"
        )

        // A12: Auth-callback URLs cannot become shared pins.
        XCTAssertNil(store.shareTabPinAcrossSpaces(tabID: authTab.id))

        // A12/A13: Explicit share creates GlobalPin and independent lazy-loaded pinned mirrors in other Spaces.
        let sharedPin = store.shareTabPinAcrossSpaces(tabID: docsTab.id)
        XCTAssertNotNil(sharedPin)
        XCTAssertEqual(store.globalPins.count, 1)
        XCTAssertEqual(store.tab(withID: docsTab.id)?.pinID, sharedPin?.id)

        let designMirror = store.tabs(inSpace: designSpace).first(where: { $0.pinID == sharedPin?.id })
        let readingMirror = store.tabs(inSpace: readingSpace).first(where: { $0.pinID == sharedPin?.id })
        XCTAssertNotNil(designMirror)
        XCTAssertNotNil(readingMirror)
        XCTAssertTrue(designMirror?.isPendingLazyLoad == true)
        XCTAssertTrue(designMirror?.isPinned == true)
        XCTAssertNotEqual(designMirror?.id, docsTab.id)

        // Closing a shared-pin tab records pinID and reopening restores it when pin still exists (A14).
        _ = store.closeTab(id: docsTab.id)
        let reopened = store.reopenLastClosedTab(in: engSpace)
        XCTAssertEqual(reopened?.isPinned, true)
        XCTAssertEqual(reopened?.pinID, sharedPin?.id)

        // Unsharing removes the GlobalPin and clears pinID.
        if let pinID = sharedPin?.id {
            store.unshareGlobalPin(pinID: pinID)
        }
        XCTAssertTrue(store.globalPins.isEmpty)
        XCTAssertNil(store.tab(withID: reopened!.id)?.pinID)
    }

    func testClosingPopupTabReturnsSelectionToOpenerTab() {
        let store = TabStore(spaces: BrowserSpace.makeDisposableTestSeeds())
        let opener = store.openNewTab(url: URL(string: "http://127.0.0.1:1/opener")!, title: "Opener")
        _ = store.openNewTab(url: URL(string: "http://127.0.0.1:1/other")!, title: "Other")
        let popup = store.openNewTab(
            in: opener.identity,
            url: nil,
            title: "New Window",
            activate: true,
            isStartPage: false,
            openerTabID: opener.id
        )
        XCTAssertFalse(popup.isStartPage, "Blank popup must NOT be treated as native Start Page (A20)")
        XCTAssertEqual(store.activeTabID, popup.id)

        // A42: Closing the popup returns selection to its opener tab instead of an unrelated neighbor.
        let result = store.closeTab(id: popup.id)
        XCTAssertEqual(result?.newlyActiveTabID, opener.id)
        XCTAssertEqual(store.activeTabID, opener.id)
    }
}
