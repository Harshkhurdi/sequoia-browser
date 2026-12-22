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
        globalPins: [GlobalPin] = []
    ) {
        let resolvedSpaces = spaces.isEmpty ? BrowserSpace.defaultSeeds : spaces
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

        self.spaces = resolvedSpaces
        self.activeSpaceID = resolvedActiveSpaceID
        self.tabs = normalizedTabs
        self.selectedTabBySpace = initialSelectedBySpace
        self.activeTabID = resolvedActiveTabID
        self.closedTabsBySpace = [:]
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

    public func canReopenClosedTab(inSpace spaceID: UUID? = nil) -> Bool {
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
        pinID: UUID? = nil
    ) -> BrowserTab {
        let targetIdentity = identity ?? .space(activeSpaceID)
        let effectivePinned = targetIdentity.isPrivate ? false : isPinned
        let effectivePinID = targetIdentity.isPrivate ? nil : pinID
        let resolvedTitle = title ?? (url == nil ? "Start Page" : URLResolver().displayDomain(for: url))

        let newTab = BrowserTab(
            identity: targetIdentity,
            pinID: effectivePinID,
            isPinned: effectivePinned,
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
    public func closeTab(id: UUID) -> TabCloseResult? {
        guard let globalIndex = tabs.firstIndex(where: { $0.id == id }) else {
            return nil
        }

        let closedTab = tabs[globalIndex]
        let visibleBefore = tabs(in: closedTab.identity)
        let closedIndexInIdentity = visibleBefore.firstIndex(where: { $0.id == id }) ?? 0

        tabs.remove(at: globalIndex)

        // Record only normal tabs in the bounded 25-entry per-Space closed-tab stack.
        if case .space(let spaceID) = closedTab.identity {
            var stack = closedTabsBySpace[spaceID] ?? []
            stack.append(
                ClosedTabRecord(
                    title: closedTab.title,
                    url: closedTab.url,
                    spaceID: spaceID,
                    wasPinned: closedTab.isPinned
                )
            )
            if stack.count > Self.maxClosedTabsPerSpace {
                stack.removeFirst(stack.count - Self.maxClosedTabsPerSpace)
            }
            closedTabsBySpace[spaceID] = stack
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

            let neighborIndex = min(closedIndexInIdentity, remainingInIdentity.count - 1)
            let neighbor = remainingInIdentity[neighborIndex]
            if selectedTabBySpace[spaceID] == id {
                selectedTabBySpace[spaceID] = neighbor.id
            }
            if activeTabID == id {
                activeTabID = neighbor.id
                touchActiveTimestamp(for: neighbor.id)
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

            let neighborIndex = min(closedIndexInIdentity, remainingInIdentity.count - 1)
            let neighbor = remainingInIdentity[neighborIndex]
            if activeTabID == id {
                activeTabID = neighbor.id
                touchActiveTimestamp(for: neighbor.id)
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
        let targetSpace = spaceID ?? activeSpaceID
        guard var stack = closedTabsBySpace[targetSpace], let record = stack.popLast() else {
            return nil
        }
        closedTabsBySpace[targetSpace] = stack
        return openNewTab(
            in: .space(targetSpace),
            url: record.url,
            title: record.title,
            activate: true,
            isPendingLazyLoad: false,
            isPinned: record.wasPinned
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

    @discardableResult
    public func togglePin(tabID: UUID) -> BrowserTab? {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
            return nil
        }
        // Private tabs can never be pinned or added to globalPins.
        guard !tabs[index].isPrivate else {
            return nil
        }

        tabs[index].isPinned.toggle()
        let isNowPinned = tabs[index].isPinned

        if isNowPinned {
            if let urlString = tabs[index].url?.absoluteString {
                if let existingPin = globalPins.first(where: { $0.url == urlString }) {
                    tabs[index].pinID = existingPin.id
                } else {
                    let pin = GlobalPin(
                        url: urlString,
                        title: tabs[index].title,
                        sortOrder: globalPins.count
                    )
                    globalPins.append(pin)
                    tabs[index].pinID = pin.id
                }
            }
        } else {
            let previousPinID = tabs[index].pinID
            tabs[index].pinID = nil
            if let previousPinID, !tabs.contains(where: { $0.pinID == previousPinID }) {
                globalPins.removeAll(where: { $0.id == previousPinID })
                reindexGlobalPins()
            }
        }

        let updatedID = tabs[index].id
        tabs = Self.normalizePinGrouping(tabs)
        return tab(withID: updatedID)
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

    @discardableResult
    public func toggleMute(tabID: UUID) -> BrowserTab? {
        updateTab(id: tabID) { tab in
            tab.isMuted.toggle()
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
