import Foundation
import Observation

/// Result returned when closing a tab so callers (`BrowserEngine`) can release
/// WebKit resources and tear down emptied private sessions deterministically.
public struct TabCloseResult: Sendable, Equatable {
    public let closedTab: BrowserTab
    public let newlyActiveTabID: UUID
    public let spawnedStartPageTab: BrowserTab?
    public let emptiedPrivateSessionID: UUID?

    public init(
        closedTab: BrowserTab,
        newlyActiveTabID: UUID,
        spawnedStartPageTab: BrowserTab? = nil,
        emptiedPrivateSessionID: UUID? = nil
    ) {
        self.closedTab = closedTab
        self.newlyActiveTabID = newlyActiveTabID
        self.spawnedStartPageTab = spawnedStartPageTab
        self.emptiedPrivateSessionID = emptiedPrivateSessionID
    }
}

/// Pure main-actor state store for Spaces, open tabs, pinned groups, active tab selection,
/// and the bounded 25-entry per-Space closed-tab stack.
///
/// Enforces privacy and UX invariants:
/// - Default Spaces preserve stable deterministic UUIDs (`BrowserSpace.defaultSeeds`).
/// - Pinned tabs always stay grouped ahead of unpinned tabs within their identity while
///   preserving relative order.
/// - Drag-and-drop reordering is restricted to the same identity and same pin group.
/// - Closing the active tab selects `remaining[min(closedIndex, remaining.count - 1)]`.
/// - Closing the last tab in a Space spawns a fresh Start Page tab so the window is never empty.
/// - Private tabs never enter `closedTabsBySpace`, never become pinned, and never leak into
///   `globalPins` or `selectedTabBySpace`.
@MainActor
@Observable
public final class TabStore {
    public static let maxClosedTabsPerSpace = 25

    public private(set) var spaces: [BrowserSpace]
    public private(set) var activeSpaceID: UUID
    public private(set) var tabs: [BrowserTab]
    public private(set) var selectedTabBySpace: [UUID: UUID]
    public private(set) var activeTabID: UUID
    public private(set) var closedTabsBySpace: [UUID: [ClosedTabRecord]]
    public private(set) var globalPins: [GlobalPin]

    public init(
        spaces: [BrowserSpace] = BrowserSpace.defaultSeeds,
        initialTabs: [BrowserTab]? = nil,
        activeSpaceID: UUID? = nil,
        globalPins: [GlobalPin] = [],
        closedTabsBySpace: [UUID: [ClosedTabRecord]] = [:]
    ) {
        let resolvedSpaces = spaces.isEmpty ? BrowserSpace.defaultSeeds : spaces
        let validSpaceIDs = Set(resolvedSpaces.map(\.id))
        let resolvedActiveSpaceID: UUID
        if let activeSpaceID, resolvedSpaces.contains(where: { $0.id == activeSpaceID }) {
            resolvedActiveSpaceID = activeSpaceID
        } else {
            resolvedActiveSpaceID = resolvedSpaces[0].id
        }

        var seedTabs = initialTabs ?? []
        if !seedTabs.contains(where: { $0.identity == .space(resolvedActiveSpaceID) }) {
            seedTabs.append(BrowserTab(identity: .space(resolvedActiveSpaceID)))
        }
        var normalizedTabs = Self.normalizePinGrouping(seedTabs)

        var initialSelectedBySpace: [UUID: UUID] = [:]
        for space in resolvedSpaces {
            if let firstInSpace = normalizedTabs.first(where: { $0.identity == .space(space.id) }) {
                initialSelectedBySpace[space.id] = firstInSpace.id
            }
        }

        let resolvedActiveTabID: UUID
        if let activeID = initialSelectedBySpace[resolvedActiveSpaceID] {
            resolvedActiveTabID = activeID
        } else {
            let fallback = BrowserTab(identity: .space(resolvedActiveSpaceID))
            normalizedTabs.append(fallback)
            initialSelectedBySpace[resolvedActiveSpaceID] = fallback.id
            resolvedActiveTabID = fallback.id
        }

        var filteredClosedTabs: [UUID: [ClosedTabRecord]] = [:]
        for (spaceID, records) in closedTabsBySpace where validSpaceIDs.contains(spaceID) && !records.isEmpty {
            filteredClosedTabs[spaceID] = Array(records.suffix(Self.maxClosedTabsPerSpace))
        }

        self.spaces = resolvedSpaces
        self.activeSpaceID = resolvedActiveSpaceID
        self.tabs = normalizedTabs
        self.selectedTabBySpace = initialSelectedBySpace
        self.activeTabID = resolvedActiveTabID
        self.closedTabsBySpace = filteredClosedTabs
        self.globalPins = globalPins
    }

    // MARK: - Queries

    public var activeSpace: BrowserSpace {
        spaces.first(where: { $0.id == activeSpaceID }) ?? spaces[0]
    }

    public var activeTab: BrowserTab {
        if let found = tabs.first(where: { $0.id == activeTabID }) {
            return found
        }
        if let spaceTab = tabs.first(where: { $0.identity == .space(activeSpaceID) }) {
            return spaceTab
        }
        return tabs[0]
    }

    public var activeIdentity: BrowsingIdentity {
        activeTab.identity
    }

    public var activeVisibleTabs: [BrowserTab] {
        tabs(in: activeIdentity)
    }

    public var activePrivateSessionID: UUID? {
        if let currentPrivate = activeTab.identity.privateSessionID {
            return currentPrivate
        }
        return tabs.first(where: \.isPrivate)?.identity.privateSessionID
    }

    public var hasActivePrivateSession: Bool {
        activePrivateSessionID != nil
    }

    public var privateTabCount: Int {
        tabs.filter(\.isPrivate).count
    }

    public func tabs(in identity: BrowsingIdentity) -> [BrowserTab] {
        tabs.filter { $0.identity == identity }
    }

    public func tabs(inSpace spaceID: UUID) -> [BrowserTab] {
        tabs(in: .space(spaceID))
    }

    public func tab(withID id: UUID) -> BrowserTab? {
        tabs.first(where: { $0.id == id })
    }

    public func closedTabs(inSpace spaceID: UUID) -> [ClosedTabRecord] {
        closedTabsBySpace[spaceID] ?? []
    }

    /// Clears the in-memory closed-tab undo stack for one Space or for all Spaces (A78).
    public func clearClosedTabs(inSpace spaceID: UUID? = nil) {
        if let spaceID {
            closedTabsBySpace.removeValue(forKey: spaceID)
        } else {
            closedTabsBySpace.removeAll()
        }
    }

    public func canReopenClosedTab(inSpace spaceID: UUID? = nil) -> Bool {
        if spaceID == nil && activeTab.isPrivate {
            return false
        }
        let targetSpace = spaceID ?? activeSpaceID
        return !(closedTabsBySpace[targetSpace]?.isEmpty ?? true)
    }

    // MARK: - Tab Lifecycle

    @discardableResult
    public func openNewTab(
        in identity: BrowsingIdentity? = nil,
        url: URL? = nil,
        title: String? = nil,
        activate: Bool = true,
        isPendingLazyLoad: Bool = false,
        isPinned: Bool = false,
        pinID: UUID? = nil,
        isStartPage: Bool? = nil,
        openerTabID: UUID? = nil
    ) -> BrowserTab {
        let targetIdentity = identity ?? activeTab.identity
        let effectivePinned = targetIdentity.isPrivate ? false : isPinned
        let effectivePinID = targetIdentity.isPrivate ? nil : pinID
        let effectiveStartPage = isStartPage ?? (url == nil)
        let resolvedTitle = title ?? (effectiveStartPage ? "Start Page" : (url.map { URLResolver().displayDomain(for: $0) } ?? "New Window"))

        let newTab = BrowserTab(
            identity: targetIdentity,
            pinID: effectivePinID,
            isPinned: effectivePinned,
            isStartPage: effectiveStartPage,
            openerTabID: openerTabID,
            title: resolvedTitle,
            url: url,
            isPendingLazyLoad: isPendingLazyLoad,
            lastActiveAt: Date()
        )

        tabs.append(newTab)
        tabs = Self.normalizePinGrouping(tabs)

        if activate {
            activeTabID = newTab.id
            if case .space(let spaceID) = targetIdentity {
                if spaces.contains(where: { $0.id == spaceID }) {
                    activeSpaceID = spaceID
                }
                selectedTabBySpace[spaceID] = newTab.id
            }
        } else if case .space(let spaceID) = targetIdentity, selectedTabBySpace[spaceID] == nil {
            selectedTabBySpace[spaceID] = newTab.id
        }

        return newTab
    }

    @discardableResult
    public func switchToActivePrivateSession() -> BrowserTab? {
        guard let sessionID = activePrivateSessionID else {
            return nil
        }
        let privateTabs = tabs(in: .privateSession(sessionID))
        guard let mostRecent = privateTabs.max(by: { $0.lastActiveAt < $1.lastActiveAt }) else {
            return nil
        }
        return selectTab(id: mostRecent.id)
    }

    @discardableResult
    public func closePrivateSession(sessionID: UUID? = nil) -> [BrowserTab] {
        guard let targetSessionID = sessionID ?? activePrivateSessionID else {
            return []
        }
        let removed = tabs.filter { $0.identity == .privateSession(targetSessionID) }
        guard !removed.isEmpty else {
            return []
        }

        let removedIDs = Set(removed.map(\.id))
        let activeWasInSession = removedIDs.contains(activeTabID)
        tabs.removeAll { $0.identity == .privateSession(targetSessionID) }

        if activeWasInSession {
            let fallback = ensureSelectedTab(inSpace: activeSpaceID)
            activeTabID = fallback.tab.id
            touchActiveTimestamp(for: fallback.tab.id)
        }
        return removed
    }

    @discardableResult
    public func closeTab(id: UUID) -> TabCloseResult? {
        guard let globalIndex = tabs.firstIndex(where: { $0.id == id }) else {
            return nil
        }

        let closedTab = tabs[globalIndex]
        let visibleBefore = tabs(in: closedTab.identity)
        let closedIndexInIdentity = visibleBefore.firstIndex(where: { $0.id == id }) ?? 0

        tabs.remove(at: globalIndex)

        // A79: Record only eligible normal tabs in the bounded 25-entry per-Space closed-tab stack.
        // Never record private tabs, OAuth/SSO callback secrets, credential URLs, or blank popups.
        if case .space(let spaceID) = closedTab.identity {
            let shouldRecordClosedTab: Bool
            if closedTab.isStartPage {
                shouldRecordClosedTab = true
            } else if let url = closedTab.url, PrivacyBoundary.isEligibleForPersistence(url: url) {
                shouldRecordClosedTab = true
            } else {
                shouldRecordClosedTab = false
            }

            if shouldRecordClosedTab {
                let safeTitle = closedTab.isStartPage
                    ? "Start Page"
                    : PrivacyBoundary.sanitizedTitle(closedTab.title, fallbackURL: closedTab.url)
                var stack = closedTabsBySpace[spaceID] ?? []
                stack.append(
                    ClosedTabRecord(
                        title: safeTitle,
                        url: closedTab.isStartPage ? nil : closedTab.url,
                        spaceID: spaceID,
                        wasPinned: closedTab.isPinned,
                        pinID: closedTab.pinID
                    )
                )
                if stack.count > Self.maxClosedTabsPerSpace {
                    stack.removeFirst(stack.count - Self.maxClosedTabsPerSpace)
                }
                closedTabsBySpace[spaceID] = stack
            }
        }

        let remainingInIdentity = tabs(in: closedTab.identity)

        switch closedTab.identity {
        case .space(let spaceID):
            if remainingInIdentity.isEmpty {
                let fresh = BrowserTab(identity: .space(spaceID))
                tabs.append(fresh)
                tabs = Self.normalizePinGrouping(tabs)
                selectedTabBySpace[spaceID] = fresh.id
                if activeTabID == id || activeSpaceID == spaceID {
                    activeTabID = fresh.id
                }
                return TabCloseResult(
                    closedTab: closedTab,
                    newlyActiveTabID: activeTabID,
                    spawnedStartPageTab: fresh,
                    emptiedPrivateSessionID: nil
                )
            }

            let nextSelected: BrowserTab
            if let openerID = closedTab.openerTabID,
               let opener = remainingInIdentity.first(where: { $0.id == openerID })
            {
                nextSelected = opener
            } else {
                let neighborIndex = min(closedIndexInIdentity, remainingInIdentity.count - 1)
                nextSelected = remainingInIdentity[neighborIndex]
            }

            if selectedTabBySpace[spaceID] == id {
                selectedTabBySpace[spaceID] = nextSelected.id
            }
            if activeTabID == id {
                activeTabID = nextSelected.id
                touchActiveTimestamp(for: nextSelected.id)
            }
            return TabCloseResult(
                closedTab: closedTab,
                newlyActiveTabID: activeTabID,
                spawnedStartPageTab: nil,
                emptiedPrivateSessionID: nil
            )

        case .privateSession(let sessionID):
            if remainingInIdentity.isEmpty {
                let fallback = ensureSelectedTab(inSpace: activeSpaceID)
                if activeTabID == id {
                    activeTabID = fallback.tab.id
                    touchActiveTimestamp(for: fallback.tab.id)
                }
                return TabCloseResult(
                    closedTab: closedTab,
                    newlyActiveTabID: activeTabID,
                    spawnedStartPageTab: fallback.spawned ? fallback.tab : nil,
                    emptiedPrivateSessionID: sessionID
                )
            }

            let nextSelected: BrowserTab
            if let openerID = closedTab.openerTabID,
               let opener = remainingInIdentity.first(where: { $0.id == openerID })
            {
                nextSelected = opener
            } else {
                let neighborIndex = min(closedIndexInIdentity, remainingInIdentity.count - 1)
                nextSelected = remainingInIdentity[neighborIndex]
            }

            if activeTabID == id {
                activeTabID = nextSelected.id
                touchActiveTimestamp(for: nextSelected.id)
            }
            return TabCloseResult(
                closedTab: closedTab,
                newlyActiveTabID: activeTabID,
                spawnedStartPageTab: nil,
                emptiedPrivateSessionID: nil
            )
        }
    }

    @discardableResult
    public func reopenLastClosedTab(in spaceID: UUID? = nil) -> BrowserTab? {
        if spaceID == nil && activeTab.isPrivate {
            return nil
        }
        let targetSpace = spaceID ?? activeSpaceID
        guard var stack = closedTabsBySpace[targetSpace], let record = stack.popLast() else {
            return nil
        }
        closedTabsBySpace[targetSpace] = stack

        let restoredPinID: UUID?
        if let candidatePinID = record.pinID,
           globalPins.contains(where: { $0.id == candidatePinID }),
           !tabs.contains(where: { $0.identity == .space(targetSpace) && $0.pinID == candidatePinID })
        {
            restoredPinID = candidatePinID
        } else {
            restoredPinID = nil
        }

        return openNewTab(
            in: .space(targetSpace),
            url: record.url,
            title: record.title,
            activate: true,
            isPendingLazyLoad: false,
            isPinned: record.wasPinned,
            pinID: restoredPinID
        )
    }

    @discardableResult
    public func duplicateTab(id: UUID) -> BrowserTab? {
        guard let sourceIndex = tabs.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let source = tabs[sourceIndex]
        let duplicate = BrowserTab(
            identity: source.identity,
            pinID: nil,
            isPinned: false,
            title: source.title,
            url: source.url,
            pageZoom: source.pageZoom,
            lastActiveAt: Date()
        )

        if source.isPinned {
            // Insert after all pinned tabs of the same identity to keep groups clean.
            tabs.append(duplicate)
        } else {
            tabs.insert(duplicate, at: sourceIndex + 1)
        }
        tabs = Self.normalizePinGrouping(tabs)

        activeTabID = duplicate.id
        if case .space(let spaceID) = source.identity {
            if spaces.contains(where: { $0.id == spaceID }) {
                activeSpaceID = spaceID
            }
            selectedTabBySpace[spaceID] = duplicate.id
        }

        return duplicate
    }

    // MARK: - Pinning & Reordering

    /// Toggles a LOCAL Space pin only (`isPinned = true, pinID = nil`).
    /// Never implicitly promotes a tab into a cross-Space `GlobalPin` (A12); callers must use
    /// `shareTabPinAcrossSpaces(tabID:)` after explicit user confirmation.
    @discardableResult
    public func togglePin(tabID: UUID) -> BrowserTab? {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
            return nil
        }
        // Private tabs can never be pinned or added to globalPins.
        guard !tabs[index].isPrivate else {
            return nil
        }

        if tabs[index].isPinned {
            tabs[index].isPinned = false
            tabs[index].pinID = nil
        } else {
            tabs[index].isPinned = true
            tabs[index].pinID = nil
        }

        let updatedID = tabs[index].id
        tabs = Self.normalizePinGrouping(tabs)
        return tab(withID: updatedID)
    }

    /// Explicitly shares a normal tab as a cross-Space `GlobalPin` and creates independent
    /// lazy-loaded mirror tabs in every other normal Space (A12/A13).
    @discardableResult
    public func shareTabPinAcrossSpaces(tabID: UUID) -> GlobalPin? {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
            return nil
        }
        let targetTab = tabs[index]
        guard !targetTab.isPrivate,
              !targetTab.isStartPage,
              let url = targetTab.url,
              PrivacyBoundary.isEligibleForSharedPin(url: url)
        else {
            return nil
        }

        let urlString = url.absoluteString
        let cleanTitle = PrivacyBoundary.sanitizedTitle(targetTab.title, fallbackURL: url)
        let pin: GlobalPin
        if let existingPinID = targetTab.pinID,
           let existing = globalPins.first(where: { $0.id == existingPinID })
        {
            pin = existing
        } else if let existingByURL = globalPins.first(where: { $0.url == urlString }) {
            pin = existingByURL
        } else {
            let created = GlobalPin(
                url: urlString,
                title: cleanTitle,
                sortOrder: globalPins.count
            )
            globalPins.append(created)
            pin = created
        }

        tabs[index].isPinned = true
        tabs[index].pinID = pin.id
        syncGlobalPinsAcrossNormalSpaces()
        return pin
    }

    /// Removes a shared `GlobalPin`, clears `pinID` on active/loaded tabs, and removes untouched
    /// lazy-loaded mirror tabs in non-active Spaces.
    public func unshareGlobalPin(pinID: UUID) {
        globalPins.removeAll(where: { $0.id == pinID })
        reindexGlobalPins()

        var removedIDs = Set<UUID>()
        for idx in tabs.indices.reversed() where tabs[idx].pinID == pinID {
            let tab = tabs[idx]
            if case .space(let spaceID) = tab.identity,
               spaceID != activeSpaceID,
               tab.isPendingLazyLoad,
               tab.id != activeTabID
            {
                let remainingInSpace = tabs.filter { $0.identity == .space(spaceID) && $0.id != tab.id }
                if !remainingInSpace.isEmpty {
                    removedIDs.insert(tab.id)
                    tabs.remove(at: idx)
                    if selectedTabBySpace[spaceID] == tab.id {
                        selectedTabBySpace[spaceID] = remainingInSpace[0].id
                    }
                    continue
                }
            }
            tabs[idx].pinID = nil
        }

        if !removedIDs.isEmpty {
            tabs = Self.normalizePinGrouping(tabs)
        }
    }

    /// Ensures every normal `BrowserSpace` contains an independent tab instance for each
    /// `GlobalPin` (spawning lazy-loaded pinned tabs in Spaces that lack one).
    public func syncGlobalPinsAcrossNormalSpaces() {
        let orderedPins = globalPins.sorted { $0.sortOrder < $1.sortOrder }
        guard !orderedPins.isEmpty else {
            tabs = Self.normalizePinGrouping(tabs)
            return
        }

        for space in spaces {
            for pin in orderedPins {
                guard let pinURL = URL(string: pin.url),
                      PrivacyBoundary.isEligibleForSharedPin(url: pinURL)
                else {
                    continue
                }
                let alreadyExists = tabs.contains {
                    $0.identity == .space(space.id) && $0.pinID == pin.id
                }
                if !alreadyExists {
                    let mirror = BrowserTab(
                        identity: .space(space.id),
                        pinID: pin.id,
                        isPinned: true,
                        isStartPage: false,
                        title: pin.title,
                        url: pinURL,
                        isPendingLazyLoad: true,
                        lastActiveAt: Date()
                    )
                    tabs.append(mirror)
                    if selectedTabBySpace[space.id] == nil {
                        selectedTabBySpace[space.id] = mirror.id
                    }
                }
            }
        }

        tabs = Self.normalizePinGrouping(tabs)
    }

    @discardableResult
    public func reorderTab(sourceID: UUID, targetID: UUID) -> Bool {
        guard sourceID != targetID,
              let sourceIndex = tabs.firstIndex(where: { $0.id == sourceID }),
              let targetIndex = tabs.firstIndex(where: { $0.id == targetID })
        else {
            return false
        }

        let source = tabs[sourceIndex]
        let target = tabs[targetIndex]

        // Reject reordering across identities (Spaces / private sessions) or across the pin boundary.
        guard source.identity == target.identity,
              source.isPinned == target.isPinned
        else {
            return false
        }

        let moved = tabs.remove(at: sourceIndex)
        tabs.insert(moved, at: targetIndex)

        // Update global pin sort order when shared pins are reordered within the pinned group.
        if source.isPinned, !globalPins.isEmpty {
            let sharedPinIDsInOrder = tabs(in: source.identity).compactMap { $0.isPinned ? $0.pinID : nil }
            if !sharedPinIDsInOrder.isEmpty {
                var reorderedGlobals: [GlobalPin] = []
                for pinID in sharedPinIDsInOrder {
                    if let pin = globalPins.first(where: { $0.id == pinID }),
                       !reorderedGlobals.contains(where: { $0.id == pin.id })
                    {
                        reorderedGlobals.append(pin)
                    }
                }
                for pin in globalPins where !reorderedGlobals.contains(where: { $0.id == pin.id }) {
                    reorderedGlobals.append(pin)
                }
                globalPins = reorderedGlobals
                reindexGlobalPins()
            }
        }

        return true
    }

    // MARK: - Selection & Space Switching

    @discardableResult
    public func selectTab(id: UUID) -> BrowserTab? {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        tabs[index].lastActiveAt = Date()
        activeTabID = id
        if case .space(let spaceID) = tabs[index].identity {
            if spaces.contains(where: { $0.id == spaceID }) {
                activeSpaceID = spaceID
            }
            selectedTabBySpace[spaceID] = id
        }
        return tabs[index]
    }

    /// Implements `⌘1`–`⌘9`: `1`–`8` select 1-based visible tab index; `9` selects the last visible tab.
    @discardableResult
    public func selectTabAtNumberKey(_ number: Int) -> BrowserTab? {
        guard (1...9).contains(number) else { return nil }
        let visible = activeVisibleTabs
        guard !visible.isEmpty else { return nil }

        let target: BrowserTab
        if number == 9 {
            target = visible[visible.count - 1]
        } else {
            let zeroBased = number - 1
            guard zeroBased < visible.count else { return nil }
            target = visible[zeroBased]
        }
        return selectTab(id: target.id)
    }

    @discardableResult
    public func selectNextTab() -> BrowserTab? {
        let visible = activeVisibleTabs
        guard !visible.isEmpty else { return nil }
        guard let currentIndex = visible.firstIndex(where: { $0.id == activeTabID }) else {
            return selectTab(id: visible[0].id)
        }
        let nextIndex = (currentIndex + 1) % visible.count
        return selectTab(id: visible[nextIndex].id)
    }

    @discardableResult
    public func selectPreviousTab() -> BrowserTab? {
        let visible = activeVisibleTabs
        guard !visible.isEmpty else { return nil }
        guard let currentIndex = visible.firstIndex(where: { $0.id == activeTabID }) else {
            return selectTab(id: visible[visible.count - 1].id)
        }
        let previousIndex = (currentIndex - 1 + visible.count) % visible.count
        return selectTab(id: visible[previousIndex].id)
    }

    @discardableResult
    public func selectSpace(id spaceID: UUID) -> BrowserTab? {
        guard spaces.contains(where: { $0.id == spaceID }) else {
            return nil
        }
        activeSpaceID = spaceID
        let selected = ensureSelectedTab(inSpace: spaceID).tab
        activeTabID = selected.id
        touchActiveTimestamp(for: selected.id)
        return tab(withID: selected.id)
    }

    // MARK: - Complete Spaces Lifecycle (Phase 4)

    @discardableResult
    public func createSpace(
        name: String,
        dotColorHexDark: String,
        dotColorHexLight: String,
        activate: Bool = true
    ) -> BrowserSpace? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        let newSpace = BrowserSpace(
            id: UUID(),
            name: trimmed,
            dotColorHexDark: dotColorHexDark,
            dotColorHexLight: dotColorHexLight,
            sortOrder: spaces.count
        )
        spaces.append(newSpace)

        let initialTab = BrowserTab(identity: .space(newSpace.id))
        tabs.append(initialTab)
        selectedTabBySpace[newSpace.id] = initialTab.id
        syncGlobalPinsAcrossNormalSpaces()

        if activate {
            activeSpaceID = newSpace.id
            activeTabID = initialTab.id
            touchActiveTimestamp(for: initialTab.id)
        }
        return newSpace
    }

    @discardableResult
    public func renameSpace(
        id: UUID,
        newName: String,
        dotColorHexDark: String? = nil,
        dotColorHexLight: String? = nil
    ) -> BrowserSpace? {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = spaces.firstIndex(where: { $0.id == id })
        else {
            return nil
        }

        spaces[index].name = trimmed
        if let dotColorHexDark {
            spaces[index].dotColorHexDark = dotColorHexDark
        }
        if let dotColorHexLight {
            spaces[index].dotColorHexLight = dotColorHexLight
        }
        return spaces[index]
    }

    public func deleteSpace(id: UUID) -> (removedTabs: [BrowserTab], fallbackActiveSpaceID: UUID)? {
        guard spaces.count > 1,
              let spaceIndex = spaces.firstIndex(where: { $0.id == id })
        else {
            return nil
        }

        let fallbackActiveSpaceID: UUID
        if activeSpaceID != id, spaces.contains(where: { $0.id == activeSpaceID }) {
            fallbackActiveSpaceID = activeSpaceID
        } else if spaceIndex > 0 {
            fallbackActiveSpaceID = spaces[spaceIndex - 1].id
        } else {
            fallbackActiveSpaceID = spaces[1].id
        }

        let activeWasInDeletedSpace = (activeTab.identity == .space(id))
        let removedTabs = tabs.filter { $0.identity == .space(id) }

        tabs.removeAll { $0.identity == .space(id) }
        selectedTabBySpace.removeValue(forKey: id)
        closedTabsBySpace.removeValue(forKey: id)
        spaces.remove(at: spaceIndex)
        for idx in spaces.indices {
            spaces[idx].sortOrder = idx
        }

        if activeSpaceID == id || activeWasInDeletedSpace {
            activeSpaceID = fallbackActiveSpaceID
            if activeWasInDeletedSpace {
                let selected = ensureSelectedTab(inSpace: fallbackActiveSpaceID).tab
                activeTabID = selected.id
                touchActiveTimestamp(for: selected.id)
            }
        }

        return (removedTabs: removedTabs, fallbackActiveSpaceID: fallbackActiveSpaceID)
    }

    // MARK: - Tab Property Mutation Helpers

    @discardableResult
    public func updateTab(id: UUID, _ mutate: (inout BrowserTab) -> Void) -> BrowserTab? {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        mutate(&tabs[index])
        if tabs[index].isPrivate {
            tabs[index].isPinned = false
            tabs[index].pinID = nil
        }
        return tabs[index]
    }

    /// Safe no-op prior to Phase 5 audio controls: public macOS `WKWebView` does not expose
    /// per-tab audio muting, so `isMuted` remains honestly `false` (A28).
    @discardableResult
    public func toggleMute(tabID: UUID) -> BrowserTab? {
        updateTab(id: tabID) { tab in
            tab.isMuted = false
        }
    }

    // MARK: - Internal Helpers

    private func ensureSelectedTab(inSpace spaceID: UUID) -> (tab: BrowserTab, spawned: Bool) {
        if let rememberedID = selectedTabBySpace[spaceID],
           let remembered = tabs.first(where: { $0.id == rememberedID && $0.identity == .space(spaceID) })
        {
            return (remembered, false)
        }
        if let first = tabs.first(where: { $0.identity == .space(spaceID) }) {
            selectedTabBySpace[spaceID] = first.id
            return (first, false)
        }
        let fresh = BrowserTab(identity: .space(spaceID))
        tabs.append(fresh)
        tabs = Self.normalizePinGrouping(tabs)
        selectedTabBySpace[spaceID] = fresh.id
        return (fresh, true)
    }

    private func touchActiveTimestamp(for tabID: UUID) {
        if let index = tabs.firstIndex(where: { $0.id == tabID }) {
            tabs[index].lastActiveAt = Date()
        }
    }

    private func reindexGlobalPins() {
        for idx in globalPins.indices {
            globalPins[idx].sortOrder = idx
        }
    }

    /// Groups pinned tabs ahead of unpinned tabs within each browsing identity while preserving
    /// relative order inside both groups and across identities.
    private static func normalizePinGrouping(_ input: [BrowserTab]) -> [BrowserTab] {
        var identityOrder: [BrowsingIdentity] = []
        var grouped: [BrowsingIdentity: (pinned: [BrowserTab], unpinned: [BrowserTab])] = [:]

        for var tab in input {
            if tab.isPrivate {
                tab.isPinned = false
                tab.pinID = nil
            }
            if grouped[tab.identity] == nil {
                identityOrder.append(tab.identity)
                grouped[tab.identity] = ([], [])
            }
            if tab.isPinned {
                grouped[tab.identity]?.pinned.append(tab)
            } else {
                grouped[tab.identity]?.unpinned.append(tab)
            }
        }

        var result: [BrowserTab] = []
        result.reserveCapacity(input.count)
        for identity in identityOrder {
            if let bucket = grouped[identity] {
                result.append(contentsOf: bucket.pinned)
                result.append(contentsOf: bucket.unpinned)
            }
        }
        return result
    }
}
