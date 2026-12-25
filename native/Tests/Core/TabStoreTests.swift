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

    func testA78ClearClosedTabsRespectsSingleSpaceAndAllSpacesScope() {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceA = spaces[0].id
        let spaceB = spaces[1].id
        let spaceC = spaces[2].id
        let store = TabStore(spaces: spaces)

        let tabA = store.openNewTab(
            in: .space(spaceA),
            url: URL(string: "https://example.org/space-a")!,
            title: "Space A Page"
        )
        let tabB = store.openNewTab(
            in: .space(spaceB),
            url: URL(string: "https://example.org/space-b")!,
            title: "Space B Page"
        )
        let tabC = store.openNewTab(
            in: .space(spaceC),
            url: URL(string: "https://example.org/space-c")!,
            title: "Space C Page"
        )

        store.closeTab(id: tabA.id)
        store.closeTab(id: tabB.id)
        store.closeTab(id: tabC.id)

        XCTAssertEqual(store.closedTabs(inSpace: spaceA).count, 1)
        XCTAssertEqual(store.closedTabs(inSpace: spaceB).count, 1)
        XCTAssertEqual(store.closedTabs(inSpace: spaceC).count, 1)
        XCTAssertTrue(store.canReopenClosedTab(inSpace: spaceA))
        XCTAssertTrue(store.canReopenClosedTab(inSpace: spaceB))

        // Clearing only Space A leaves Space B and Space C closed-tab stacks untouched.
        store.clearClosedTabs(inSpace: spaceA)
        XCTAssertTrue(store.closedTabs(inSpace: spaceA).isEmpty)
        XCTAssertFalse(store.canReopenClosedTab(inSpace: spaceA))
        XCTAssertNil(store.reopenLastClosedTab(in: spaceA))

        XCTAssertEqual(store.closedTabs(inSpace: spaceB).count, 1)
        XCTAssertEqual(store.closedTabs(inSpace: spaceB).first?.title, "Space B Page")
        XCTAssertEqual(store.closedTabs(inSpace: spaceC).count, 1)
        XCTAssertTrue(store.canReopenClosedTab(inSpace: spaceB))

        // Clearing with `nil` clears every Space's closed-tab undo stack.
        store.clearClosedTabs(inSpace: nil)
        XCTAssertTrue(store.closedTabsBySpace.isEmpty)
        XCTAssertTrue(store.closedTabs(inSpace: spaceB).isEmpty)
        XCTAssertTrue(store.closedTabs(inSpace: spaceC).isEmpty)
        XCTAssertFalse(store.canReopenClosedTab(inSpace: spaceB))
        XCTAssertFalse(store.canReopenClosedTab(inSpace: spaceC))
    }

    func testA79ClosingSensitiveOrCredentialTabOmitsSecretsAndSanitizesAuthTitles() {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceA = spaces[0].id
        let store = TabStore(spaces: spaces)

        // 1. Embedded credentials URL must be completely omitted from closed-tab history.
        let credentialTab = store.openNewTab(
            in: .space(spaceA),
            url: URL(string: "https://user:pass@example.org/secret")!,
            title: "Secret Credentials"
        )
        store.closeTab(id: credentialTab.id)
        XCTAssertTrue(
            store.closedTabs(inSpace: spaceA).isEmpty,
            "Credential-bearing URL must never enter closedTabsBySpace"
        )

        // 2. OAuth/SSO sensitive query parameters must be completely omitted from closed-tab history.
        let oauthTab = store.openNewTab(
            in: .space(spaceA),
            url: URL(string: "https://example.org/oauth/callback?code=secret&id_token=jwt&state=xyz")!,
            title: "Sign-in Callback"
        )
        store.closeTab(id: oauthTab.id)
        XCTAssertTrue(
            store.closedTabs(inSpace: spaceA).isEmpty,
            "Auth-secret callback URL must never enter closedTabsBySpace"
        )

        // 3. Blank non-StartPage popup (`isStartPage == false, url == nil`) must not enter closed-tab history.
        let blankPopup = store.openNewTab(
            in: .space(spaceA),
            url: nil,
            title: "New Window",
            isStartPage: false
        )
        store.closeTab(id: blankPopup.id)
        XCTAssertTrue(store.closedTabs(inSpace: spaceA).isEmpty)

        // 4. Clean URL with sensitive auth title (Bearer token / JWT / secret assignment) must sanitize title.
        let bearerTitleTab = store.openNewTab(
            in: .space(spaceA),
            url: URL(string: "https://example.org/account")!,
            title: "Account Bearer supersecrettoken12345"
        )
        store.closeTab(id: bearerTitleTab.id)

        let jwtTitleTab = store.openNewTab(
            in: .space(spaceA),
            url: URL(string: "https://docs.example.org/profile")!,
            title: "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3OCJ9.signature"
        )
        store.closeTab(id: jwtTitleTab.id)

        let closed = store.closedTabs(inSpace: spaceA)
        XCTAssertEqual(closed.count, 2)
        XCTAssertEqual(closed[0].url, URL(string: "https://example.org/account")!)
        XCTAssertEqual(closed[0].title, "example.org")
        XCTAssertFalse(closed[0].title.contains("supersecrettoken12345"))

        XCTAssertEqual(closed[1].url, URL(string: "https://docs.example.org/profile")!)
        XCTAssertEqual(closed[1].title, "docs.example.org")
        XCTAssertFalse(closed[1].title.contains("eyJhbGci"))
    }

    func testA82InitWithClosedTabsPreservesValidBoundedStacksAndDropsUnknownSpaces() {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceA = spaces[0].id
        let spaceB = spaces[1].id
        let spaceC = spaces[2].id
        let unknownSpaceID = UUID()

        let oversizedStack = (1...30).map { index in
            ClosedTabRecord(
                title: "Tab \(index)",
                url: URL(string: "https://example.org/item/\(index)")!,
                spaceID: spaceA
            )
        }
        let spaceBStack = [
            ClosedTabRecord(
                title: "Design One",
                url: URL(string: "https://example.org/design/1")!,
                spaceID: spaceB
            ),
            ClosedTabRecord(
                title: "Design Two",
                url: URL(string: "https://example.org/design/2")!,
                spaceID: spaceB
            ),
        ]
        let unknownStack = [
            ClosedTabRecord(
                title: "Orphaned",
                url: URL(string: "https://example.org/orphan")!,
                spaceID: unknownSpaceID
            ),
        ]

        let store = TabStore(
            spaces: spaces,
            closedTabsBySpace: [
                spaceA: oversizedStack,
                spaceB: spaceBStack,
                spaceC: [],
                unknownSpaceID: unknownStack,
            ]
        )

        let retainedA = store.closedTabs(inSpace: spaceA)
        XCTAssertEqual(retainedA.count, TabStore.maxClosedTabsPerSpace)
        XCTAssertEqual(retainedA.first?.title, "Tab 6", "Newest 25 entries must be retained when truncating")
        XCTAssertEqual(retainedA.last?.title, "Tab 30")

        XCTAssertEqual(store.closedTabs(inSpace: spaceB).map(\.title), ["Design One", "Design Two"])
        XCTAssertNil(store.closedTabsBySpace[spaceC], "Empty closed-tab stacks should not be stored")
        XCTAssertNil(store.closedTabsBySpace[unknownSpaceID], "Unknown Space IDs must be dropped")
        XCTAssertEqual(Set(store.closedTabsBySpace.keys), [spaceA, spaceB])
    }

    func testPhase4CreateAndRenameSpaceValidateNamesAndManageSelection() {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let store = TabStore(spaces: spaces)

        // Create a shared GlobalPin so we verify newly created Spaces receive a lazy mirror too.
        let sharedTab = store.openNewTab(
            in: .space(engSpace),
            url: URL(string: "https://docs.swift.org")!,
            title: "Swift Docs"
        )
        let sharedPin = store.shareTabPinAcrossSpaces(tabID: sharedTab.id)
        XCTAssertNotNil(sharedPin)

        // Empty or whitespace-only names are rejected.
        XCTAssertNil(store.createSpace(name: "   \n ", dotColorHexDark: "#FB7185", dotColorHexLight: "#E11D48"))
        XCTAssertEqual(store.spaces.count, 3)

        // Create Space without activating -> stays on Engineering, spawns Start Page + lazy shared pin mirror.
        let backgroundSpace = store.createSpace(
            name: "  Research  ",
            dotColorHexDark: "#FB7185",
            dotColorHexLight: "#E11D48",
            activate: false
        )
        XCTAssertNotNil(backgroundSpace)
        XCTAssertEqual(backgroundSpace?.name, "Research")
        XCTAssertEqual(backgroundSpace?.sortOrder, 3)
        XCTAssertEqual(store.activeSpaceID, engSpace)
        if let researchID = backgroundSpace?.id {
            let researchTabs = store.tabs(inSpace: researchID)
            XCTAssertTrue(researchTabs.contains(where: \.isStartPage))
            XCTAssertTrue(researchTabs.contains(where: { $0.pinID == sharedPin?.id && $0.isPendingLazyLoad }))
            XCTAssertNotNil(store.selectedTabBySpace[researchID])
        }

        // Create Space with activate = true -> switches activeSpaceID & activeTabID to its Start Page.
        let activeNewSpace = store.createSpace(
            name: "Personal",
            dotColorHexDark: "#FBBF24",
            dotColorHexLight: "#D97706",
            activate: true
        )
        XCTAssertNotNil(activeNewSpace)
        XCTAssertEqual(store.activeSpaceID, activeNewSpace?.id)
        XCTAssertTrue(store.activeTab.isStartPage)
        XCTAssertEqual(activeNewSpace?.sortOrder, 4)

        // Rename validates non-empty name, unknown ID, and updates optional colors.
        if let personalID = activeNewSpace?.id {
            XCTAssertNil(store.renameSpace(id: personalID, newName: "   "))
            XCTAssertNil(store.renameSpace(id: UUID(), newName: "Missing"))
            let renamed = store.renameSpace(
                id: personalID,
                newName: "  Studio  ",
                dotColorHexDark: "#22D3EE",
                dotColorHexLight: "#0891B2"
            )
            XCTAssertEqual(renamed?.name, "Studio")
            XCTAssertEqual(renamed?.dotColorHexDark, "#22D3EE")
            XCTAssertEqual(renamed?.dotColorHexLight, "#0891B2")
            XCTAssertEqual(store.spaces.first(where: { $0.id == personalID })?.name, "Studio")
        }
    }

    func testPhase4DeleteSpaceProtectsLastSpaceSelectsDeterministicFallbackAndPreservesGlobalPins() {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let designSpace = spaces[1].id
        let readingSpace = spaces[2].id
        let store = TabStore(spaces: spaces)

        let sharedTab = store.openNewTab(
            in: .space(engSpace),
            url: URL(string: "https://example.org/shared")!,
            title: "Shared"
        )
        let globalPin = store.shareTabPinAcrossSpaces(tabID: sharedTab.id)
        XCTAssertNotNil(globalPin)

        let designWork = store.openNewTab(
            in: .space(designSpace),
            url: URL(string: "https://example.org/design-work")!,
            title: "Design Work"
        )
        let designClosed = store.openNewTab(
            in: .space(designSpace),
            url: URL(string: "https://example.org/design-closed")!,
            title: "Design Closed"
        )
        store.closeTab(id: designClosed.id)
        XCTAssertEqual(store.closedTabs(inSpace: designSpace).count, 1)

        // Delete active middle Space (Design, index 1) -> falls back to previous Space (Engineering, index 0).
        store.selectTab(id: designWork.id)
        XCTAssertEqual(store.activeSpaceID, designSpace)
        let designDeletion = store.deleteSpace(id: designSpace)
        XCTAssertNotNil(designDeletion)
        XCTAssertEqual(designDeletion?.fallbackActiveSpaceID, engSpace)
        XCTAssertTrue(designDeletion?.removedTabs.contains(where: { $0.id == designWork.id }) == true)
        XCTAssertEqual(store.activeSpaceID, engSpace)
        XCTAssertTrue(store.tabs(inSpace: designSpace).isEmpty)
        XCTAssertNil(store.selectedTabBySpace[designSpace])
        XCTAssertTrue(store.closedTabs(inSpace: designSpace).isEmpty)
        XCTAssertEqual(store.spaces.map(\.id), [engSpace, readingSpace])
        XCTAssertEqual(store.spaces.map(\.sortOrder), [0, 1])
        XCTAssertEqual(store.globalPins, [globalPin!], "Deleting a Space must preserve globalPins")
        XCTAssertTrue(store.tabs(inSpace: readingSpace).contains(where: { $0.pinID == globalPin?.id }))

        // Deleting activeSpaceID while viewing a Private tab keeps Private tab active while updating activeSpaceID.
        let privateTab = store.openNewTab(
            in: .privateSession(UUID()),
            url: URL(string: "https://example.org/private")!,
            title: "Private",
            activate: true
        )
        XCTAssertEqual(store.activeTabID, privateTab.id)
        XCTAssertEqual(store.activeSpaceID, engSpace)

        let engDeletion = store.deleteSpace(id: engSpace)
        XCTAssertEqual(engDeletion?.fallbackActiveSpaceID, readingSpace)
        XCTAssertEqual(store.activeSpaceID, readingSpace)
        XCTAssertEqual(store.activeTabID, privateTab.id, "Deleting a normal Space must not eject user from Private tab")
        XCTAssertEqual(store.spaces.map(\.id), [readingSpace])
        XCTAssertEqual(store.spaces.map(\.sortOrder), [0])

        // Last remaining Space cannot be deleted.
        XCTAssertNil(store.deleteSpace(id: readingSpace))
        XCTAssertEqual(store.spaces.count, 1)
        XCTAssertEqual(store.spaces[0].id, readingSpace)
    }
}
