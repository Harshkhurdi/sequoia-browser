import AppKit
import Foundation
import Observation
import WebKit

/// Guarantees a WebKit delegate completion/decision handler is called at most once,
/// and supports deterministic cancellation on tab closure or teardown.
@MainActor
final class OnceCompletion<Value> {
    private var handler: (@MainActor (Value) -> Void)?
    private let fallback: Value

    init(fallback: Value, handler: @escaping @MainActor (Value) -> Void) {
        self.fallback = fallback
        self.handler = handler
    }

    var isPending: Bool {
        handler != nil
    }

    func complete(with value: Value) {
        guard let handler else { return }
        self.handler = nil
        handler(value)
    }

    func cancel() {
        complete(with: fallback)
    }
}

/// Main-actor browser controller coordinating `TabStore`, `WebViewRegistry`, `URLResolver`,
/// `BrowserSettings`, and WebKit navigation/UI delegates.
@MainActor
@Observable
public final class BrowserEngine {
    public static let minimumZoom: Double = 0.5
    public static let maximumZoom: Double = 3.0
    public static let zoomStep: Double = 0.1

    private static let popupRateWindowSeconds: TimeInterval = 1.5
    private static let maxPopupsPerWindow = 2
    private static let maxAlertMessageLength = 2_000

    public let runtime: RuntimeEnvironment
    public private(set) var tabStore: TabStore
    public let registry: WebViewRegistryManaging
    public let urlResolver: URLResolving
    public let commandSearch: CommandSearching
    public let storage: BrowserStorageManaging
    public let downloadManager: DownloadManager
    public var settings: BrowserSettings

    /// Surfaces database corruption recovery information from Phase 3 GRDB storage when present.
    public var databaseRecoveryNotice: DatabaseRecoveryNotice?

    /// Native Find in Page state backed by public `WKWebView.find(_:configuration:)`.
    public var findState: FindInPageState = FindInPageState()

    /// Editable 6-slot Start Page favorites per normal Space (empty by default; never populated with demo mocks).
    public var favoritesBySpace: [UUID: [FavoriteSlot]]

    /// In-memory bookmarks and history snapshots for the active Space (populated by Phase 3 storage).
    public var bookmarksForActiveSpace: [BookmarkRecord] = []
    public var recentHistoryForActiveSpace: [HistoryRecord] = []

    /// Surfaces the most recent URL validation rejection (`javascript:`, `file:`, credentials, malformed URL).
    public var lastRejectionNotice: URLRejectionReason?
    /// Optional status notice when an unsolicited popup storm is suppressed.
    public var lastPopupBlockedNotice: String?

    /// Phase 3 persistence hook fired on committed normal-Space navigations (never fired for private tabs).
    @ObservationIgnored
    public var onNavigationCommitted: (@MainActor (BrowserTab, URL, String) -> Void)?

    /// Phase 3 persistence hook fired when normal-Space session topology changes (never fired for private tabs).
    @ObservationIgnored
    public var onSessionChanged: (@MainActor () -> Void)?

    /// Phase 3 persistence hook fired when `settings` is mutated through settings helpers.
    @ObservationIgnored
    public var onSettingsChanged: (@MainActor (BrowserSettings) -> Void)?

    /// Phase 3 persistence hook fired when a Space's 6 editable Start Page favorite slots change.
    @ObservationIgnored
    public var onFavoritesChanged: (@MainActor (UUID, [FavoriteSlot]) -> Void)?

    @ObservationIgnored
    private var delegateCoordinator: WebKitDelegateCoordinator?

    @ObservationIgnored
    private var observationsByTab: [UUID: [NSKeyValueObservation]] = [:]

    @ObservationIgnored
    private var tabIDByWebView: [ObjectIdentifier: UUID] = [:]

    @ObservationIgnored
    private var pendingDialogCancellations: [UUID: [UUID: @MainActor () -> Void]] = [:]

    @ObservationIgnored
    private var popupTimestampsByOpener: [UUID: [Date]] = [:]

    @ObservationIgnored
    private var lastCommittedURLByTab: [UUID: URL] = [:]

    @ObservationIgnored
    private let fileUploadChooser: FileUploadChoosing

    @ObservationIgnored
    private var findGeneration: UInt64 = 0

    @ObservationIgnored
    private var pendingSessionSaveTask: Task<Void, Never>?

    @ObservationIgnored
    private var pendingHistoryTasks: [Task<Void, Never>] = []

    public init(
        runtime: RuntimeEnvironment = RuntimeEnvironment.detect(),
        tabStore: TabStore = TabStore(),
        registry: WebViewRegistryManaging = WebViewRegistry(),
        urlResolver: URLResolving = URLResolver(),
        commandSearch: CommandSearching = CommandSearchEngine(),
        storage: BrowserStorageManaging = NoOpBrowserStorage(),
        destinationChooser: DownloadDestinationChoosing? = nil,
        fileUploadChooser: FileUploadChoosing? = nil,
        settings: BrowserSettings = .default
    ) {
        var initialFavorites: [UUID: [FavoriteSlot]] = [:]
        for space in tabStore.spaces {
            initialFavorites[space.id] = FavoriteSlot.emptySlots(for: space.id)
        }

        self.runtime = runtime
        self.tabStore = tabStore
        self.registry = registry
        self.urlResolver = urlResolver
        self.commandSearch = commandSearch
        self.storage = storage
        self.downloadManager = DownloadManager(
            storage: storage,
            destinationChooser: destinationChooser,
            runtime: runtime
        )
        self.fileUploadChooser = fileUploadChooser ?? SystemFileUploadChooser(runtime: runtime)
        self.settings = settings
        self.favoritesBySpace = initialFavorites
        self.delegateCoordinator = WebKitDelegateCoordinator(engine: self)
    }

    // MARK: - Observed Convenience State

    public var spaces: [BrowserSpace] { tabStore.spaces }
    public var activeSpaceID: UUID { tabStore.activeSpaceID }
    public var activeSpace: BrowserSpace { tabStore.activeSpace }
    public var tabs: [BrowserTab] { tabStore.tabs }
    public var activeVisibleTabs: [BrowserTab] { tabStore.activeVisibleTabs }
    public var activeTabID: UUID { tabStore.activeTabID }
    public var activeTab: BrowserTab { tabStore.activeTab }
    public var globalPins: [GlobalPin] { tabStore.globalPins }
    public var canReopenClosedTab: Bool { tabStore.canReopenClosedTab() }

    public var activeDisplayDomain: String {
        urlResolver.displayDomain(for: activeTab.url)
    }

    public var activeDisplayURLString: String {
        urlResolver.displayURLString(for: activeTab.url)
    }

    public var activeSpaceFavorites: [FavoriteSlot] {
        favoritesBySpace[activeSpaceID] ?? FavoriteSlot.emptySlots(for: activeSpaceID)
    }

    // MARK: - Start Page Favorites, Command Search & Settings Helpers (Phase 2)

    public func updateFavoriteSlot(
        spaceID: UUID? = nil,
        slotIndex: Int,
        title: String,
        url: String?
    ) {
        let targetSpaceID = spaceID ?? activeSpaceID
        var slots = favoritesBySpace[targetSpaceID] ?? FavoriteSlot.emptySlots(for: targetSpaceID)
        guard slots.indices.contains(slotIndex) else { return }

        let trimmedURL = url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedURL.isEmpty {
            slots[slotIndex] = FavoriteSlot(slotIndex: slotIndex, spaceID: targetSpaceID)
            favoritesBySpace[targetSpaceID] = slots
            onFavoritesChanged?(targetSpaceID, slots)
            persistStartFavorites(spaceID: targetSpaceID, slots: slots)
            return
        }

        let resolution = urlResolver.resolve(trimmedURL, searchConfig: settings.searchProvider)
        switch resolution {
        case .navigate(let validatedURL):
            lastRejectionNotice = nil
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty
                ? urlResolver.displayDomain(for: validatedURL)
                : trimmedTitle
            slots[slotIndex] = FavoriteSlot(
                slotIndex: slotIndex,
                spaceID: targetSpaceID,
                title: resolvedTitle,
                url: validatedURL.absoluteString,
                bookmarkID: slots[slotIndex].bookmarkID
            )
            favoritesBySpace[targetSpaceID] = slots
            onFavoritesChanged?(targetSpaceID, slots)
            persistStartFavorites(spaceID: targetSpaceID, slots: slots)

        case .rejected(let reason):
            lastRejectionNotice = reason

        case .startPage, .search:
            lastRejectionNotice = .malformedURL
        }
    }

    public func clearFavoriteSlot(spaceID: UUID? = nil, slotIndex: Int) {
        updateFavoriteSlot(spaceID: spaceID, slotIndex: slotIndex, title: "", url: nil)
    }

    public func searchCommands(query: String, openInNewTab: Bool) -> [CommandPaletteItem] {
        commandSearch.search(
            query: query,
            openTabs: activeVisibleTabs,
            favorites: activeSpaceFavorites,
            bookmarks: bookmarksForActiveSpace,
            history: recentHistoryForActiveSpace,
            activeIdentity: activeTab.identity,
            openInNewTab: openInNewTab,
            searchConfig: settings.searchProvider
        )
    }

    /// Asynchronously merges FTS5 bookmarks & history from `storage` with open tabs & favorites.
    /// Private sessions bypass persistent storage completely (zero normal-profile suggestions).
    public func searchCommandsAsync(query: String, openInNewTab: Bool) async -> [CommandPaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if activeTab.isPrivate || trimmed.isEmpty {
            return searchCommands(query: query, openInNewTab: openInNewTab)
        }

        let spaceID = activeSpaceID
        let storage = self.storage
        async let dbBookmarksTask: [BookmarkRecord] = (try? await storage.searchBookmarks(
            spaceID: spaceID,
            query: trimmed,
            limit: 15
        )) ?? []
        async let dbHistoryTask: [HistoryRecord] = (try? await storage.searchHistory(
            spaceID: spaceID,
            query: trimmed,
            limit: 20
        )) ?? []

        let (dbBookmarks, dbHistory) = await (dbBookmarksTask, dbHistoryTask)
        guard !Task.isCancelled else {
            return []
        }

        var mergedBookmarks = bookmarksForActiveSpace
        var seenBookmarkURLs = Set(mergedBookmarks.map(\.url))
        for record in dbBookmarks where seenBookmarkURLs.insert(record.url).inserted {
            mergedBookmarks.append(record)
        }

        var mergedHistory = recentHistoryForActiveSpace
        var seenHistoryURLs = Set(mergedHistory.map(\.url))
        for record in dbHistory where seenHistoryURLs.insert(record.url).inserted {
            mergedHistory.append(record)
        }

        return commandSearch.search(
            query: query,
            openTabs: activeVisibleTabs,
            favorites: activeSpaceFavorites,
            bookmarks: mergedBookmarks,
            history: mergedHistory,
            activeIdentity: activeTab.identity,
            openInNewTab: openInNewTab,
            searchConfig: settings.searchProvider
        )
    }

    // MARK: - Downloads Facade (Phase 3)

    public var downloads: [DownloadRecord] {
        downloadManager.downloads(for: activeTab.identity)
    }

    public var hasActiveDownloads: Bool {
        downloadManager.hasActiveDownloads
    }

    public func cancelDownload(id: UUID) {
        downloadManager.cancelDownload(id: id)
    }

    public func removeDownloadRecord(id: UUID) {
        downloadManager.removeDownloadRecord(id: id)
    }

    public func openDownloadedFileExplicitly(id: UUID) {
        downloadManager.openDownloadedFileExplicitly(id: id)
    }

    public func revealDownloadedFileInFinder(id: UUID) {
        downloadManager.revealDownloadedFileInFinder(id: id)
    }

    // MARK: - Find in Page (Public WKWebView.find API — Honest matchFound)

    public func presentFindBar() {
        findState.isPresented = true
    }

    public func dismissFindBar() {
        findGeneration &+= 1
        let previousCaseSensitive = findState.caseSensitive
        findState = FindInPageState(
            isPresented: false,
            query: "",
            matchFound: nil,
            caseSensitive: previousCaseSensitive
        )
    }

    public func performFind(query: String) {
        findState.isPresented = true
        findState.query = query
        executeFind(backwards: false)
    }

    public func findNext() {
        guard !findState.query.isEmpty else {
            findState.matchFound = nil
            return
        }
        executeFind(backwards: false)
    }

    public func findPrevious() {
        guard !findState.query.isEmpty else {
            findState.matchFound = nil
            return
        }
        executeFind(backwards: true)
    }

    private func executeFind(backwards: Bool) {
        findGeneration &+= 1
        let generation = findGeneration
        let query = findState.query

        guard !query.isEmpty, !activeTab.isStartPage, let webView = activeWebView else {
            findState.matchFound = nil
            return
        }

        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = findState.caseSensitive
        config.wraps = true

        webView.find(query, configuration: config) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, self.findGeneration == generation else { return }
                self.findState.matchFound = result.matchFound
            }
        }
    }

    // MARK: - Bookmarks & Space Metadata Persistence (Normal Spaces Only)

    public var isCurrentTabBookmarked: Bool {
        guard !activeTab.isPrivate, let urlString = activeTab.url?.absoluteString else {
            return false
        }
        return bookmarksForActiveSpace.contains(where: { $0.url == urlString })
    }

    public func toggleBookmarkForCurrentTab() {
        guard !activeTab.isPrivate,
              let spaceID = activeTab.identity.spaceID,
              let url = activeTab.url
        else {
            return
        }

        let urlString = url.absoluteString
        let title = activeTab.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? urlResolver.displayDomain(for: url)
            : activeTab.title
        let storage = self.storage

        if bookmarksForActiveSpace.contains(where: { $0.url == urlString }) {
            bookmarksForActiveSpace.removeAll(where: { $0.url == urlString })
            Task { @MainActor [weak self] in
                try? await storage.deleteBookmarkByURL(spaceID: spaceID, url: urlString)
                await self?.refreshBookmarksAndFavorites(for: spaceID)
            }
        } else {
            let record = BookmarkRecord(
                spaceID: spaceID,
                title: title,
                url: urlString,
                isStartFavorite: false,
                sortOrder: bookmarksForActiveSpace.count
            )
            bookmarksForActiveSpace.append(record)
            Task { @MainActor [weak self] in
                _ = try? await storage.upsertBookmark(record)
                await self?.refreshBookmarksAndFavorites(for: spaceID)
            }
        }
    }

    public func removeBookmark(id: Int64) {
        guard !activeTab.isPrivate, let spaceID = activeTab.identity.spaceID else { return }
        bookmarksForActiveSpace.removeAll(where: { $0.id == id })
        let storage = self.storage
        Task { @MainActor [weak self] in
            try? await storage.deleteBookmark(id: id)
            await self?.refreshBookmarksAndFavorites(for: spaceID)
        }
    }

    public func refreshSpaceMetadata() async {
        let spaceID = activeSpaceID
        await refreshBookmarksAndFavorites(for: spaceID)
        let recent = (try? await storage.listRecentHistory(spaceID: spaceID, limit: 100)) ?? []
        if activeSpaceID == spaceID {
            recentHistoryForActiveSpace = recent
        }
        await downloadManager.loadNormalDownloads(for: spaceID)
    }

    private func refreshBookmarksAndFavorites(for spaceID: UUID) async {
        let bookmarks = (try? await storage.listBookmarks(spaceID: spaceID)) ?? []
        let startFavorites = (try? await storage.listStartFavorites(spaceID: spaceID)) ?? []

        if !startFavorites.isEmpty {
            var slots = FavoriteSlot.emptySlots(for: spaceID)
            for favorite in startFavorites {
                let idx = favorite.sortOrder
                if slots.indices.contains(idx) {
                    slots[idx] = FavoriteSlot(
                        slotIndex: idx,
                        spaceID: spaceID,
                        title: favorite.title,
                        url: favorite.url,
                        bookmarkID: favorite.id
                    )
                }
            }
            favoritesBySpace[spaceID] = slots
        }

        if activeSpaceID == spaceID {
            bookmarksForActiveSpace = bookmarks
        }
    }

    private func persistStartFavorites(spaceID: UUID, slots: [FavoriteSlot]) {
        let storage = self.storage
        Task {
            try? await storage.saveStartFavorites(spaceID: spaceID, slots: slots)
        }
    }

    // MARK: - Session Persistence & Restoration (Normal Spaces Only)

    /// Produces a normal-browsing-only `SessionSnapshot`. Private tabs are NEVER included.
    public func makeSessionSnapshot() -> SessionSnapshot {
        let normalSpaces = tabStore.spaces
        var savedTabs: [SavedTabRecord] = []
        var validNormalTabIDsBySpace: [UUID: Set<UUID>] = [:]

        for space in normalSpaces {
            let spaceTabs = tabStore.tabs(inSpace: space.id)
            var idSet = Set<UUID>()
            for (index, tab) in spaceTabs.enumerated() where !tab.isPrivate {
                idSet.insert(tab.id)
                savedTabs.append(
                    SavedTabRecord(
                        id: tab.id,
                        spaceID: space.id,
                        pinID: tab.isPinned ? tab.pinID : nil,
                        title: tab.title,
                        url: tab.url?.absoluteString,
                        sortOrder: index,
                        lastActiveAt: tab.lastActiveAt
                    )
                )
            }
            validNormalTabIDsBySpace[space.id] = idSet
        }

        var selectedNormalBySpace: [UUID: UUID] = [:]
        for (spaceID, tabID) in tabStore.selectedTabBySpace {
            if validNormalTabIDsBySpace[spaceID]?.contains(tabID) == true {
                selectedNormalBySpace[spaceID] = tabID
            }
        }

        return SessionSnapshot(
            spaces: normalSpaces,
            globalPins: tabStore.globalPins,
            savedTabs: savedTabs,
            selectedTabBySpace: selectedNormalBySpace,
            activeSpaceID: tabStore.activeSpaceID
        )
    }

    public func persistSessionNow() async {
        let snapshot = makeSessionSnapshot()
        try? await storage.saveSessionSnapshot(snapshot)
    }

    public func restoreSession() async {
        databaseRecoveryNotice = await storage.recoveryNotice

        guard let snapshot = try? await storage.loadSessionSnapshot(),
              !snapshot.spaces.isEmpty
        else {
            await refreshSpaceMetadata()
            return
        }

        // Tear down existing live views before swapping in restored state.
        for existingTab in tabStore.tabs {
            teardownTabResources(for: existingTab.id)
        }

        let resolvedActiveSpaceID: UUID
        if snapshot.spaces.contains(where: { $0.id == snapshot.activeSpaceID }) {
            resolvedActiveSpaceID = snapshot.activeSpaceID
        } else {
            resolvedActiveSpaceID = snapshot.spaces[0].id
        }

        let sortedSaved = snapshot.savedTabs.sorted { lhs, rhs in
            if lhs.spaceID != rhs.spaceID {
                return lhs.spaceID.uuidString < rhs.spaceID.uuidString
            }
            return lhs.sortOrder < rhs.sortOrder
        }

        let savedInActiveSpace = sortedSaved.filter { $0.spaceID == resolvedActiveSpaceID }
        let foregroundTabID: UUID?
        if let remembered = snapshot.selectedTabBySpace[resolvedActiveSpaceID],
           savedInActiveSpace.contains(where: { $0.id == remembered })
        {
            foregroundTabID = remembered
        } else {
            foregroundTabID = savedInActiveSpace.first?.id
        }

        var restoredTabs: [BrowserTab] = []
        restoredTabs.reserveCapacity(sortedSaved.count)
        for saved in sortedSaved {
            var validatedURL: URL?
            if let rawURL = saved.url, !rawURL.isEmpty {
                if case .navigate(let safeURL) = urlResolver.resolve(rawURL, searchConfig: settings.searchProvider) {
                    validatedURL = safeURL
                }
            }

            let isForeground = (saved.id == foregroundTabID)
            let shouldLazyLoad = (validatedURL != nil) && !isForeground
            let tab = BrowserTab(
                id: saved.id,
                identity: .space(saved.spaceID),
                pinID: saved.pinID,
                isPinned: saved.pinID != nil,
                title: saved.title,
                url: validatedURL,
                isPendingLazyLoad: shouldLazyLoad,
                lastActiveAt: saved.lastActiveAt
            )
            restoredTabs.append(tab)
        }

        let restoredStore = TabStore(
            spaces: snapshot.spaces,
            initialTabs: restoredTabs,
            activeSpaceID: resolvedActiveSpaceID,
            globalPins: snapshot.globalPins
        )

        for (spaceID, selectedID) in snapshot.selectedTabBySpace {
            if restoredStore.tab(withID: selectedID)?.identity == .space(spaceID) {
                restoredStore.selectTab(id: selectedID)
            }
        }
        restoredStore.selectSpace(id: resolvedActiveSpaceID)

        self.tabStore = restoredStore

        var updatedFavorites: [UUID: [FavoriteSlot]] = [:]
        for space in restoredStore.spaces {
            updatedFavorites[space.id] = favoritesBySpace[space.id] ?? FavoriteSlot.emptySlots(for: space.id)
        }
        self.favoritesBySpace = updatedFavorites

        // Load ONLY the foreground active tab (if it has a non-nil URL); all background tabs remain lazy.
        let foregroundTab = self.activeTab
        if !foregroundTab.isStartPage, let url = foregroundTab.url {
            loadValidatedURL(url, in: foregroundTab.id)
        }

        await refreshSpaceMetadata()
    }

    // MARK: - Destructive Browsing Data Clearing (Never Deletes User Files on Disk)

    public func clearCurrentSpaceData(
        clearHistory: Bool,
        clearSiteData: Bool,
        clearDownloads: Bool
    ) async {
        cancelPendingPersistenceTasks()
        let targetSpaceID = activeSpaceID

        if clearSiteData {
            for tab in tabStore.tabs(inSpace: targetSpaceID) {
                teardownTabResources(for: tab.id)
            }
            let remainingOtherTabs = tabStore.tabs.filter { $0.identity != .space(targetSpaceID) }
            let freshStart = BrowserTab(identity: .space(targetSpaceID))
            let rebuiltStore = TabStore(
                spaces: tabStore.spaces,
                initialTabs: remainingOtherTabs + [freshStart],
                activeSpaceID: targetSpaceID,
                globalPins: tabStore.globalPins
            )
            for (spaceID, tabID) in tabStore.selectedTabBySpace where spaceID != targetSpaceID {
                if rebuiltStore.tab(withID: tabID)?.identity == .space(spaceID) {
                    rebuiltStore.selectTab(id: tabID)
                }
            }
            rebuiltStore.selectSpace(id: targetSpaceID)
            self.tabStore = rebuiltStore
        }

        try? await storage.clearSpaceData(
            spaceID: targetSpaceID,
            clearHistory: clearHistory,
            clearDownloads: clearDownloads
        )

        if clearHistory {
            recentHistoryForActiveSpace = []
        }
        if clearDownloads {
            downloadManager.clearNormalDownloadRecords(for: targetSpaceID)
        }
        if clearSiteData {
            await registry.clearWebsiteData(for: .space(targetSpaceID))
        }

        await persistSessionNow()
        await refreshSpaceMetadata()
    }

    public func clearAllBrowsingData() async {
        cancelPendingPersistenceTasks()

        let currentSpaces = tabStore.spaces
        let currentActiveSpace = tabStore.activeSpaceID
        let privateTabs = tabStore.tabs.filter(\.isPrivate)

        for tab in tabStore.tabs where !tab.isPrivate {
            teardownTabResources(for: tab.id)
        }

        let freshStart = BrowserTab(identity: .space(currentActiveSpace))
        self.tabStore = TabStore(
            spaces: currentSpaces,
            initialTabs: [freshStart] + privateTabs,
            activeSpaceID: currentActiveSpace,
            globalPins: []
        )

        try? await storage.clearAllNormalData()
        recentHistoryForActiveSpace = []
        bookmarksForActiveSpace = []
        var resetFavorites: [UUID: [FavoriteSlot]] = [:]
        for space in currentSpaces {
            resetFavorites[space.id] = FavoriteSlot.emptySlots(for: space.id)
        }
        favoritesBySpace = resetFavorites
        downloadManager.clearNormalDownloadRecords(for: nil)

        for space in currentSpaces {
            await registry.clearWebsiteData(for: .space(space.id))
        }

        await persistSessionNow()
    }

    private func cancelPendingPersistenceTasks() {
        pendingSessionSaveTask?.cancel()
        pendingSessionSaveTask = nil
        for task in pendingHistoryTasks {
            task.cancel()
        }
        pendingHistoryTasks.removeAll()
    }

    private func notifyNormalSessionChanged() {
        onSessionChanged?()
        guard !runtime.isRunningTests else { return }
        pendingSessionSaveTask?.cancel()
        pendingSessionSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await self?.persistSessionNow()
        }
    }

    public func updateSettings(_ transform: (inout BrowserSettings) -> Void) {
        var updated = settings
        transform(&updated)
        settings = updated
        onSettingsChanged?(updated)
    }

    public func toggleTabPosition() {
        updateSettings { $0 = $0.toggledTabPosition() }
    }

    public func setTabArchitecture(_ arch: TabArchitecture) {
        updateSettings { current in
            current.tabArchitecture = arch
            switch arch {
            case .compactTop:
                current.preferredTopLayout = .compactTop
            case .classicTop:
                current.preferredTopLayout = .classicTop
            case .verticalSidebar:
                current.sidebarCollapsed = false
            }
        }
    }

    public func toggleSidebarCollapsed() {
        updateSettings { current in
            if current.tabArchitecture == .verticalSidebar {
                current.sidebarCollapsed.toggle()
            } else {
                current.tabArchitecture = .verticalSidebar
                current.sidebarCollapsed = false
            }
        }
    }

    public func cycleTabArchitecture() {
        updateSettings { $0 = $0.cycledTabArchitecture() }
    }

    public func toggleTheme() {
        updateSettings { current in
            switch current.theme {
            case .dark:
                current.theme = .light
            case .light:
                current.theme = .dark
            case .system:
                current.theme = .light
            }
        }
    }

    /// Returns the live `WKWebView` for the active tab, or `nil` when the active tab is on Start Page.
    public var activeWebView: WKWebView? {
        let tab = activeTab
        guard !tab.isStartPage else { return nil }
        return registry.existingWebView(for: tab.id)
    }

    public func webView(for tabID: UUID) -> WKWebView? {
        guard let tab = tabStore.tab(withID: tabID), !tab.isStartPage else {
            return nil
        }
        return registry.existingWebView(for: tabID)
    }

    // MARK: - Navigation

    @discardableResult
    public func navigate(input: String, inNewTab: Bool = false) -> NavigationInputResolution {
        lastRejectionNotice = nil
        let resolution = urlResolver.resolve(input, searchConfig: settings.searchProvider)

        switch resolution {
        case .startPage:
            if inNewTab {
                openNewTab(in: activeTab.identity, url: nil, activate: true)
            } else {
                navigateActiveTabToStartPage(preserveForward: false)
            }

        case .navigate(let url), .search(_, let url):
            if inNewTab {
                openNewTab(in: activeTab.identity, url: url, activate: true)
            } else {
                loadValidatedURL(url, in: activeTabID)
            }

        case .rejected(let reason):
            lastRejectionNotice = reason
        }

        return resolution
    }

    /// Routes an already-constructed URL (e.g. dragged, restored, bookmarked, or externally opened)
    /// through the same top-level HTTP(S) validation gate before loading.
    @discardableResult
    public func navigate(url: URL, in tabID: UUID? = nil) -> NavigationInputResolution {
        lastRejectionNotice = nil
        let resolution = urlResolver.resolve(url.absoluteString, searchConfig: settings.searchProvider)
        switch resolution {
        case .navigate(let validatedURL):
            loadValidatedURL(validatedURL, in: tabID ?? activeTabID)
        case .rejected(let reason):
            lastRejectionNotice = reason
        case .startPage, .search:
            lastRejectionNotice = .malformedURL
        }
        return resolution
    }

    public func goBack() {
        let tab = activeTab
        guard !tab.isStartPage else { return }

        if let webView = registry.existingWebView(for: tab.id), webView.canGoBack {
            tabStore.updateTab(id: tab.id) { current in
                current.lastError = nil
                current.isWebContentTerminated = false
            }
            webView.goBack()
            return
        }

        // Cross the native Start Page back boundary cleanly.
        if tab.hasStartPageBackBoundary {
            registry.existingWebView(for: tab.id)?.stopLoading()
            navigateActiveTabToStartPage(preserveForward: true)
        }
    }

    public func goForward() {
        let tab = activeTab

        if tab.isStartPage {
            guard tab.hasWebForwardFromStartPage else { return }
            let existingView = registry.existingWebView(for: tab.id)
            let restoredURL = existingView?.url ?? lastCommittedURLByTab[tab.id]
            guard let restoredURL else {
                tabStore.updateTab(id: tab.id) { $0.hasWebForwardFromStartPage = false }
                return
            }

            let restoredTitle: String
            if let pageTitle = existingView?.title, !pageTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                restoredTitle = pageTitle
            } else {
                restoredTitle = urlResolver.displayDomain(for: restoredURL)
            }

            tabStore.updateTab(id: tab.id) { current in
                current.url = restoredURL
                current.title = restoredTitle
                current.hasWebForwardFromStartPage = false
                current.canGoBack = existingView?.canGoBack ?? false
                current.canGoForward = existingView?.canGoForward ?? false
                current.lastError = nil
                current.isWebContentTerminated = false
            }
            if existingView == nil {
                loadValidatedURL(restoredURL, in: tab.id)
            }
            return
        }

        if let webView = registry.existingWebView(for: tab.id), webView.canGoForward {
            tabStore.updateTab(id: tab.id) { current in
                current.lastError = nil
                current.isWebContentTerminated = false
            }
            webView.goForward()
        }
    }

    public func reload() {
        let tab = activeTab
        guard !tab.isStartPage else { return }

        tabStore.updateTab(id: tab.id) { current in
            current.lastError = nil
            current.isWebContentTerminated = false
        }

        if let webView = registry.existingWebView(for: tab.id) {
            if webView.url != nil {
                webView.reload()
            } else if let url = tab.url {
                webView.load(URLRequest(url: url))
            }
        } else if let url = tab.url {
            loadValidatedURL(url, in: tab.id)
        }
    }

    public func hardReload() {
        let tab = activeTab
        guard !tab.isStartPage else { return }

        tabStore.updateTab(id: tab.id) { current in
            current.lastError = nil
            current.isWebContentTerminated = false
        }

        if let webView = registry.existingWebView(for: tab.id) {
            if webView.url != nil {
                webView.reloadFromOrigin()
            } else if let url = tab.url {
                webView.load(URLRequest(url: url))
            }
        } else if let url = tab.url {
            loadValidatedURL(url, in: tab.id)
        }
    }

    public func stopLoading() {
        let tab = activeTab
        registry.existingWebView(for: tab.id)?.stopLoading()
        tabStore.updateTab(id: tab.id) { current in
            current.isLoading = false
        }
    }

    public func retryFailedNavigation() {
        let tab = activeTab
        let targetURL = tab.lastError?.failingURL ?? tab.url
        tabStore.updateTab(id: tab.id) { current in
            current.lastError = nil
            current.isWebContentTerminated = false
        }
        guard let targetURL else { return }
        loadValidatedURL(targetURL, in: tab.id)
    }

    // MARK: - Zoom Controls

    public func setZoom(delta: Double, for tabID: UUID? = nil) {
        let targetID = tabID ?? activeTabID
        guard let tab = tabStore.tab(withID: targetID) else { return }
        let clamped = min(Self.maximumZoom, max(Self.minimumZoom, (tab.pageZoom + delta).rounded(toPlaces: 2)))
        applyZoom(clamped, to: targetID)
    }

    public func zoomIn(for tabID: UUID? = nil) {
        setZoom(delta: Self.zoomStep, for: tabID)
    }

    public func zoomOut(for tabID: UUID? = nil) {
        setZoom(delta: -Self.zoomStep, for: tabID)
    }

    public func resetZoom(for tabID: UUID? = nil) {
        applyZoom(1.0, to: tabID ?? activeTabID)
    }

    private func applyZoom(_ zoom: Double, to tabID: UUID) {
        let clamped = min(Self.maximumZoom, max(Self.minimumZoom, zoom))
        tabStore.updateTab(id: tabID) { $0.pageZoom = clamped }
        registry.existingWebView(for: tabID)?.pageZoom = clamped
    }

    // MARK: - Tab & Space Operations

    @discardableResult
    public func openNewTab(
        in identity: BrowsingIdentity? = nil,
        url: URL? = nil,
        title: String? = nil,
        activate: Bool = true,
        isPendingLazyLoad: Bool = false
    ) -> BrowserTab {
        let targetIdentity = identity ?? .space(activeSpaceID)
        var validatedURL: URL?
        if let url {
            if case .navigate(let safeURL) = urlResolver.resolve(url.absoluteString, searchConfig: settings.searchProvider) {
                validatedURL = safeURL
            } else {
                lastRejectionNotice = .malformedURL
                validatedURL = nil
            }
        }

        let created = tabStore.openNewTab(
            in: targetIdentity,
            url: validatedURL,
            title: title,
            activate: activate,
            isPendingLazyLoad: isPendingLazyLoad
        )

        if let validatedURL, !isPendingLazyLoad {
            loadValidatedURL(validatedURL, in: created.id)
        }

        if !created.isPrivate {
            notifyNormalSessionChanged()
        }
        return tabStore.tab(withID: created.id) ?? created
    }

    @discardableResult
    public func openNewPrivateTab(sessionID: UUID? = nil, url: URL? = nil) -> BrowserTab {
        let targetSessionID = sessionID ?? activeTab.identity.privateSessionID ?? UUID()
        return openNewTab(in: .privateSession(targetSessionID), url: url, activate: true)
    }

    public func closeTab(id: UUID? = nil) {
        let targetID = id ?? activeTabID
        teardownTabResources(for: targetID)
        guard let result = tabStore.closeTab(id: targetID) else {
            return
        }

        if let emptiedSessionID = result.emptiedPrivateSessionID {
            downloadManager.clearPrivateDownloads(for: emptiedSessionID)
            Task { @MainActor [weak self] in
                await self?.registry.destroyPrivateSession(emptiedSessionID)
            }
        }

        ensureActiveTabLoadedIfPending()

        if !result.closedTab.isPrivate {
            notifyNormalSessionChanged()
        }
    }

    @discardableResult
    public func reopenClosedTab() -> BrowserTab? {
        guard let reopened = tabStore.reopenLastClosedTab(in: activeSpaceID) else {
            return nil
        }
        if let url = reopened.url {
            loadValidatedURL(url, in: reopened.id)
        }
        notifyNormalSessionChanged()
        return tabStore.tab(withID: reopened.id) ?? reopened
    }

    @discardableResult
    public func duplicateTab(id: UUID? = nil) -> BrowserTab? {
        let targetID = id ?? activeTabID
        guard let duplicated = tabStore.duplicateTab(id: targetID) else {
            return nil
        }
        if let url = duplicated.url {
            loadValidatedURL(url, in: duplicated.id)
        }
        if !duplicated.isPrivate {
            notifyNormalSessionChanged()
        }
        return tabStore.tab(withID: duplicated.id) ?? duplicated
    }

    public func togglePin(tabID: UUID? = nil) {
        let targetID = tabID ?? activeTabID
        guard let updated = tabStore.togglePin(tabID: targetID) else { return }
        if !updated.isPrivate {
            notifyNormalSessionChanged()
        }
    }

    public func reorderTabs(sourceID: UUID, targetID: UUID) {
        guard tabStore.reorderTab(sourceID: sourceID, targetID: targetID) else { return }
        if !activeTab.isPrivate {
            notifyNormalSessionChanged()
        }
    }

    public func selectTab(id: UUID) {
        guard tabStore.selectTab(id: id) != nil else { return }
        ensureActiveTabLoadedIfPending()
        if !activeTab.isPrivate {
            notifyNormalSessionChanged()
        }
    }

    public func selectTabAtNumberKey(_ number: Int) {
        guard tabStore.selectTabAtNumberKey(number) != nil else { return }
        ensureActiveTabLoadedIfPending()
    }

    public func selectNextTab() {
        guard tabStore.selectNextTab() != nil else { return }
        ensureActiveTabLoadedIfPending()
    }

    public func selectPreviousTab() {
        guard tabStore.selectPreviousTab() != nil else { return }
        ensureActiveTabLoadedIfPending()
    }

    public func selectSpace(id spaceID: UUID) {
        guard tabStore.selectSpace(id: spaceID) != nil else { return }
        ensureActiveTabLoadedIfPending()
        notifyNormalSessionChanged()
        Task { @MainActor [weak self] in
            await self?.refreshSpaceMetadata()
        }
    }

    public func toggleMute(tabID: UUID? = nil) {
        let targetID = tabID ?? activeTabID
        tabStore.toggleMute(tabID: targetID)
    }

    public func clearWebsiteData(for identity: BrowsingIdentity) async {
        await registry.clearWebsiteData(for: identity)
    }

    /// Ensures a restored lazy-loaded tab loads its URL when activated.
    public func ensureActiveTabLoadedIfPending() {
        let tab = activeTab
        guard tab.isPendingLazyLoad, let url = tab.url else { return }
        tabStore.updateTab(id: tab.id) { $0.isPendingLazyLoad = false }
        loadValidatedURL(url, in: tab.id)
    }

    // MARK: - Policy & Recovery (Exposed for Focused Unit Tests)

    /// Evaluates navigation policy for a WebKit navigation action URL.
    public func navigationPolicy(for url: URL?, isMainFrame: Bool) -> WKNavigationActionPolicy {
        guard let url else {
            return .cancel
        }
        let lowerScheme = url.scheme?.lowercased() ?? ""

        if isMainFrame {
            if url.absoluteString.lowercased() == "about:blank" {
                return .allow
            }
            guard lowerScheme == "http" || lowerScheme == "https" else {
                return .cancel
            }
            guard !hasEmbeddedCredentials(url) else {
                return .cancel
            }
            return .allow
        }

        // Subframes may legitimately use `http`, `https`, `about:blank`, `about:srcdoc`, or `blob`.
        if lowerScheme == "http" || lowerScheme == "https" {
            return hasEmbeddedCredentials(url) ? .cancel : .allow
        }
        let absoluteLower = url.absoluteString.lowercased()
        if absoluteLower == "about:blank" || absoluteLower == "about:srcdoc" || lowerScheme == "blob" {
            return .allow
        }
        return .cancel
    }

    /// Marks the tab as terminated so UI displays a visible reload recovery banner without auto-reloading.
    public func handleWebContentProcessTerminated(for tabID: UUID) {
        tabStore.updateTab(id: tabID) { tab in
            tab.isWebContentTerminated = true
            tab.isLoading = false
        }
    }

    // MARK: - Internal WebKit Management

    private func navigateActiveTabToStartPage(preserveForward: Bool) {
        let tabID = activeTabID
        tabStore.updateTab(id: tabID) { tab in
            tab.url = nil
            tab.title = "Start Page"
            tab.isLoading = false
            tab.estimatedProgress = 0
            tab.lastError = nil
            tab.isWebContentTerminated = false
            tab.hasWebForwardFromStartPage = preserveForward
            if !preserveForward {
                tab.hasStartPageBackBoundary = false
            }
        }
    }

    private func loadValidatedURL(_ url: URL, in tabID: UUID) {
        guard let existingTab = tabStore.tab(withID: tabID) else { return }
        let wasOnStartPage = existingTab.isStartPage

        tabStore.updateTab(id: tabID) { tab in
            tab.url = url
            if wasOnStartPage {
                tab.hasStartPageBackBoundary = true
            }
            tab.hasWebForwardFromStartPage = false
            tab.isPendingLazyLoad = false
            tab.isWebContentTerminated = false
            tab.lastError = nil
            tab.isLoading = true
            tab.estimatedProgress = 0.05
            if tab.title == "Start Page" || tab.title.isEmpty {
                tab.title = urlResolver.displayDomain(for: url)
            }
        }

        guard let updatedTab = tabStore.tab(withID: tabID) else { return }
        let webView = prepareWebView(for: updatedTab, inheritedConfiguration: nil)
        webView.load(URLRequest(url: url))
    }

    private func prepareWebView(
        for tab: BrowserTab,
        inheritedConfiguration: WKWebViewConfiguration?
    ) -> WKWebView {
        let webView = registry.webView(for: tab, inheritedConfiguration: inheritedConfiguration)
        tabIDByWebView[ObjectIdentifier(webView)] = tab.id

        if webView.navigationDelegate !== delegateCoordinator {
            webView.navigationDelegate = delegateCoordinator
        }
        if webView.uiDelegate !== delegateCoordinator {
            webView.uiDelegate = delegateCoordinator
        }

        if observationsByTab[tab.id] == nil {
            observeWebView(webView, for: tab.id)
        }

        if let concreteRegistry = registry as? WebViewRegistry {
            concreteRegistry.registerCleanupHandler(for: tab.id) { [weak self] in
                self?.cleanupInternalStateOnly(for: tab.id)
            }
        }

        return webView
    }

    private func observeWebView(_ webView: WKWebView, for tabID: UUID) {
        invalidateObservers(for: tabID)

        let observations: [NSKeyValueObservation] = [
            webView.observe(\.title, options: [.new]) { [weak self] observedView, _ in
                Task { @MainActor [weak self, weak observedView] in
                    guard let self, let observedView else { return }
                    self.syncObservedState(from: observedView, for: tabID)
                }
            },
            webView.observe(\.url, options: [.new]) { [weak self] observedView, _ in
                Task { @MainActor [weak self, weak observedView] in
                    guard let self, let observedView else { return }
                    self.syncObservedState(from: observedView, for: tabID)
                }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] observedView, _ in
                Task { @MainActor [weak self, weak observedView] in
                    guard let self, let observedView else { return }
                    self.syncObservedState(from: observedView, for: tabID)
                }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] observedView, _ in
                Task { @MainActor [weak self, weak observedView] in
                    guard let self, let observedView else { return }
                    self.syncObservedState(from: observedView, for: tabID)
                }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] observedView, _ in
                Task { @MainActor [weak self, weak observedView] in
                    guard let self, let observedView else { return }
                    self.syncObservedState(from: observedView, for: tabID)
                }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] observedView, _ in
                Task { @MainActor [weak self, weak observedView] in
                    guard let self, let observedView else { return }
                    self.syncObservedState(from: observedView, for: tabID)
                }
            },
        ]
        observationsByTab[tabID] = observations
    }

    private func invalidateObservers(for tabID: UUID) {
        guard let tokens = observationsByTab.removeValue(forKey: tabID) else { return }
        for token in tokens {
            token.invalidate()
        }
    }

    private func cancelPendingDialogs(for tabID: UUID) {
        guard let pending = pendingDialogCancellations.removeValue(forKey: tabID) else { return }
        for cancel in pending.values {
            cancel()
        }
    }

    private func teardownTabResources(for tabID: UUID) {
        cleanupInternalStateOnly(for: tabID)
        registry.removeWebView(for: tabID)
    }

    private func cleanupInternalStateOnly(for tabID: UUID) {
        cancelPendingDialogs(for: tabID)
        invalidateObservers(for: tabID)
        if tabID == activeTabID {
            findGeneration &+= 1
        }
        popupTimestampsByOpener.removeValue(forKey: tabID)
        lastCommittedURLByTab.removeValue(forKey: tabID)
        if let webView = registry.existingWebView(for: tabID) {
            tabIDByWebView.removeValue(forKey: ObjectIdentifier(webView))
        }
        let staleKeys = tabIDByWebView.compactMap { key, value in
            value == tabID ? key : nil
        }
        for key in staleKeys {
            tabIDByWebView.removeValue(forKey: key)
        }
    }

    fileprivate func lookupTabID(for webView: WKWebView) -> UUID? {
        if let cached = tabIDByWebView[ObjectIdentifier(webView)] {
            return cached
        }
        if let concreteRegistry = registry as? WebViewRegistry {
            return concreteRegistry.tabID(for: webView)
        }
        return nil
    }

    private func syncObservedState(from webView: WKWebView, for tabID: UUID) {
        guard let currentTab = tabStore.tab(withID: tabID) else { return }
        // Never overwrite native Start Page state with background KVO emissions from a preserved WKWebView.
        guard !currentTab.isStartPage else { return }

        let liveURL = webView.url
        let trimmedTitle = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines)

        tabStore.updateTab(id: tabID) { tab in
            if let liveURL,
               let scheme = liveURL.scheme?.lowercased(),
               scheme == "http" || scheme == "https"
            {
                tab.url = liveURL
            }
            if let trimmedTitle, !trimmedTitle.isEmpty {
                tab.title = trimmedTitle
            } else if let displayURL = tab.url {
                tab.title = urlResolver.displayDomain(for: displayURL)
            }
            tab.isLoading = webView.isLoading
            tab.estimatedProgress = webView.estimatedProgress
            tab.canGoBack = webView.canGoBack
            tab.canGoForward = webView.canGoForward
        }
    }

    private func hasEmbeddedCredentials(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return true
        }
        return components.user != nil
            || components.password != nil
            || components.percentEncodedUser != nil
            || components.percentEncodedPassword != nil
    }

    // MARK: - Delegate Event Handlers

    fileprivate func handleDecidePolicy(
        for webView: WKWebView,
        navigationAction: WKNavigationAction,
        completion: OnceCompletion<WKNavigationActionPolicy>
    ) {
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let policy = navigationPolicy(for: navigationAction.request.url, isMainFrame: isMainFrame)
        completion.complete(with: policy)
    }

    fileprivate func handleDidStartProvisionalNavigation(for webView: WKWebView) {
        guard let tabID = lookupTabID(for: webView) else { return }
        tabStore.updateTab(id: tabID) { tab in
            guard !tab.isStartPage else { return }
            tab.isLoading = true
            tab.lastError = nil
            tab.isWebContentTerminated = false
        }
        syncObservedState(from: webView, for: tabID)
    }

    fileprivate func handleDidReceiveServerRedirect(for webView: WKWebView) {
        guard let tabID = lookupTabID(for: webView) else { return }
        // Immediately reflect the redirected host so the address bar never hides redirects.
        syncObservedState(from: webView, for: tabID)
    }

    fileprivate func handleDidCommitNavigation(for webView: WKWebView) {
        guard let tabID = lookupTabID(for: webView) else { return }
        registry.recordCommittedLoad(for: tabID)
        syncObservedState(from: webView, for: tabID)

        if let updatedTab = tabStore.tab(withID: tabID), let url = updatedTab.url {
            lastCommittedURLByTab[tabID] = url
            if !updatedTab.isPrivate {
                onNavigationCommitted?(updatedTab, url, updatedTab.title)
                recordNormalHistoryVisit(for: updatedTab, url: url)
                notifyNormalSessionChanged()
            }
        }
    }

    fileprivate func handleDidFinishNavigation(for webView: WKWebView) {
        guard let tabID = lookupTabID(for: webView) else { return }
        syncObservedState(from: webView, for: tabID)
        tabStore.updateTab(id: tabID) { tab in
            guard !tab.isStartPage else { return }
            tab.isLoading = false
            tab.estimatedProgress = 1.0
        }
        // Update stored history title once the page's final <title> has settled (normal Spaces only).
        if let updatedTab = tabStore.tab(withID: tabID),
           !updatedTab.isPrivate,
           let url = updatedTab.url
        {
            recordNormalHistoryVisit(for: updatedTab, url: url)
        }
    }

    private func recordNormalHistoryVisit(for tab: BrowserTab, url: URL) {
        guard !tab.isPrivate, let spaceID = tab.identity.spaceID else { return }
        let storage = self.storage
        let urlString = url.absoluteString
        let title = tab.title
        let visitedAt = Date()
        let task = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            try? await storage.recordHistoryVisit(
                spaceID: spaceID,
                url: urlString,
                title: title,
                visitedAt: visitedAt
            )
            guard !Task.isCancelled, let self, self.activeSpaceID == spaceID else { return }
            if let recent = try? await storage.listRecentHistory(spaceID: spaceID, limit: 100) {
                self.recentHistoryForActiveSpace = recent
            }
        }
        pendingHistoryTasks.append(task)
        if pendingHistoryTasks.count > 32 {
            pendingHistoryTasks.removeFirst(pendingHistoryTasks.count - 32)
        }
    }

    fileprivate func handleDecidePolicyForResponse(
        _ navigationResponse: WKNavigationResponse,
        completion: OnceCompletion<WKNavigationResponsePolicy>
    ) {
        if !navigationResponse.canShowMIMEType {
            completion.complete(with: .download)
            return
        }
        if let httpResponse = navigationResponse.response as? HTTPURLResponse {
            let disposition = httpResponse.value(forHTTPHeaderField: "Content-Disposition")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if let disposition, disposition.hasPrefix("attachment") {
                completion.complete(with: .download)
                return
            }
        }
        completion.complete(with: .allow)
    }

    fileprivate func handleDownloadStarted(_ download: WKDownload, from webView: WKWebView) {
        guard let tabID = lookupTabID(for: webView),
              let tab = tabStore.tab(withID: tabID)
        else {
            download.cancel { _ in }
            return
        }
        let sourceOrigin = webView.url?.host ?? tab.url?.host
        downloadManager.attachDownload(download, identity: tab.identity, sourceOrigin: sourceOrigin)
    }

    internal func handleFileUploadRequest(
        for tabID: UUID?,
        allowsMultipleSelection: Bool,
        allowsDirectories: Bool,
        completion: OnceCompletion<[URL]?>
    ) {
        let dialogID = UUID()
        let chooser = self.fileUploadChooser
        let task = Task { @MainActor [weak self] in
            let selected = await chooser.chooseFiles(
                allowsMultipleSelection: allowsMultipleSelection,
                allowsDirectories: allowsDirectories
            )
            if let tabID {
                self?.pendingDialogCancellations[tabID]?.removeValue(forKey: dialogID)
            }
            if Task.isCancelled {
                completion.cancel()
            } else {
                completion.complete(with: selected)
            }
        }

        if let tabID {
            pendingDialogCancellations[tabID, default: [:]][dialogID] = {
                task.cancel()
                completion.cancel()
            }
        }
    }

    fileprivate func handleNavigationFailure(for webView: WKWebView, error: any Error) {
        guard let tabID = lookupTabID(for: webView) else { return }
        let nsError = error as NSError

        // Ignore benign cancellations (new navigation started, redirect, or download handoff).
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            return
        }

        let failingURL = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
            ?? (nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:))
            ?? webView.url

        let certificateCodes: Set<Int> = [
            NSURLErrorSecureConnectionFailed,
            NSURLErrorServerCertificateHasBadDate,
            NSURLErrorServerCertificateUntrusted,
            NSURLErrorServerCertificateHasUnknownRoot,
            NSURLErrorServerCertificateNotYetValid,
            NSURLErrorClientCertificateRejected,
            NSURLErrorClientCertificateRequired,
        ]
        let isCertError = nsError.domain == NSURLErrorDomain && certificateCodes.contains(nsError.code)

        tabStore.updateTab(id: tabID) { tab in
            guard !tab.isStartPage else { return }
            tab.isLoading = false
            tab.lastError = TabErrorState(
                message: nsError.localizedDescription,
                failingURL: failingURL,
                isCertificateError: isCertError,
                errorCode: nsError.code
            )
        }
    }

    fileprivate func handleWebContentProcessDidTerminate(for webView: WKWebView) {
        guard let tabID = lookupTabID(for: webView) else { return }
        handleWebContentProcessTerminated(for: tabID)
    }

    fileprivate func handleCreatePopupWebView(
        openerWebView: WKWebView,
        configuration: WKWebViewConfiguration,
        navigationAction: WKNavigationAction
    ) -> WKWebView? {
        guard navigationAction.targetFrame == nil,
              let openerTabID = lookupTabID(for: openerWebView),
              let openerTab = tabStore.tab(withID: openerTabID)
        else {
            return nil
        }

        // Validate destination URL when provided (allow `nil` or `about:blank` for script-initialized popups).
        var initialURL: URL?
        if let requestedURL = navigationAction.request.url {
            if requestedURL.absoluteString.lowercased() == "about:blank" {
                initialURL = nil
            } else if navigationPolicy(for: requestedURL, isMainFrame: true) == .allow {
                initialURL = requestedURL
            } else {
                lastRejectionNotice = .disallowedScheme(requestedURL.scheme?.lowercased() ?? "unknown")
                return nil
            }
        }

        // Suppress unsolicited popup storms via a bounded sliding window per opener tab.
        let now = Date()
        var recentTimestamps = (popupTimestampsByOpener[openerTabID] ?? []).filter {
            now.timeIntervalSince($0) <= Self.popupRateWindowSeconds
        }
        if recentTimestamps.count >= Self.maxPopupsPerWindow {
            popupTimestampsByOpener[openerTabID] = recentTimestamps
            lastPopupBlockedNotice = "Blocked repeated popups from \(urlResolver.displayDomain(for: openerTab.url))."
            return nil
        }
        recentTimestamps.append(now)
        popupTimestampsByOpener[openerTabID] = recentTimestamps

        // Preserve opener's exact `BrowsingIdentity` AND WebKit's exact supplied `configuration`.
        let popupTab = tabStore.openNewTab(
            in: openerTab.identity,
            url: initialURL,
            title: initialURL.map { urlResolver.displayDomain(for: $0) } ?? "New Window",
            activate: true
        )
        let popupWebView = prepareWebView(for: popupTab, inheritedConfiguration: configuration)

        if !popupTab.isPrivate {
            onSessionChanged?()
        }
        return popupWebView
    }

    fileprivate func handleWebViewDidClose(_ webView: WKWebView) {
        guard let tabID = lookupTabID(for: webView) else { return }
        closeTab(id: tabID)
    }

    fileprivate func handleJavaScriptAlert(
        webView: WKWebView,
        message: String,
        frame: WKFrameInfo,
        completion: OnceCompletion<Void>
    ) {
        guard !runtime.isRunningTests, let window = webView.window else {
            completion.cancel()
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "\(Self.displayOrigin(for: frame, webView: webView)) says:"
        alert.informativeText = Self.boundedMessage(message)
        alert.addButton(withTitle: "OK")

        presentManagedAlert(alert, in: window, for: lookupTabID(for: webView)) { _ in
            completion.complete(with: ())
        } onCancel: {
            completion.cancel()
        }
    }

    fileprivate func handleJavaScriptConfirm(
        webView: WKWebView,
        message: String,
        frame: WKFrameInfo,
        completion: OnceCompletion<Bool>
    ) {
        guard !runtime.isRunningTests, let window = webView.window else {
            completion.cancel()
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "\(Self.displayOrigin(for: frame, webView: webView)) asks:"
        alert.informativeText = Self.boundedMessage(message)
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")

        presentManagedAlert(alert, in: window, for: lookupTabID(for: webView)) { response in
            completion.complete(with: response == .alertFirstButtonReturn)
        } onCancel: {
            completion.cancel()
        }
    }

    fileprivate func handleJavaScriptTextInput(
        webView: WKWebView,
        prompt: String,
        defaultText: String?,
        frame: WKFrameInfo,
        completion: OnceCompletion<String?>
    ) {
        guard !runtime.isRunningTests, let window = webView.window else {
            completion.cancel()
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "\(Self.displayOrigin(for: frame, webView: webView)) prompts:"
        alert.informativeText = Self.boundedMessage(prompt)
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")

        let inputField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        inputField.stringValue = defaultText ?? ""
        alert.accessoryView = inputField
        alert.window.initialFirstResponder = inputField

        presentManagedAlert(alert, in: window, for: lookupTabID(for: webView)) { response in
            if response == .alertFirstButtonReturn {
                completion.complete(with: inputField.stringValue)
            } else {
                completion.complete(with: nil)
            }
        } onCancel: {
            completion.cancel()
        }
    }

    private func presentManagedAlert(
        _ alert: NSAlert,
        in window: NSWindow,
        for tabID: UUID?,
        onResponse: @escaping @MainActor (NSApplication.ModalResponse) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        let dialogID = UUID()
        if let tabID {
            pendingDialogCancellations[tabID, default: [:]][dialogID] = { [weak window, weak alertWindow = alert.window] in
                if let window, let alertWindow {
                    window.endSheet(alertWindow, returnCode: .cancel)
                }
                onCancel()
            }
        }

        alert.beginSheetModal(for: window) { [weak self] response in
            if let tabID {
                self?.pendingDialogCancellations[tabID]?.removeValue(forKey: dialogID)
            }
            onResponse(response)
        }
    }

    private static func displayOrigin(for frame: WKFrameInfo, webView: WKWebView) -> String {
        let originHost = frame.securityOrigin.host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !originHost.isEmpty {
            let port = frame.securityOrigin.port
            if port > 0 && port != 80 && port != 443 {
                return "\(originHost):\(port)"
            }
            return originHost
        }
        if let frameHost = frame.request.url?.host, !frameHost.isEmpty {
            return frameHost
        }
        if let viewHost = webView.url?.host, !viewHost.isEmpty {
            return viewHost
        }
        return "This page"
    }

    private static func boundedMessage(_ raw: String) -> String {
        guard raw.count > maxAlertMessageLength else { return raw }
        return String(raw.prefix(maxAlertMessageLength)) + "…"
    }
}

// MARK: - Dedicated Main-Actor WebKit Delegate Coordinator

@MainActor
private final class WebKitDelegateCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    weak var engine: BrowserEngine?

    init(engine: BrowserEngine) {
        self.engine = engine
    }

    // MARK: WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let completion = OnceCompletion<WKNavigationActionPolicy>(fallback: .cancel, handler: decisionHandler)
        guard let engine else {
            completion.cancel()
            return
        }
        engine.handleDecidePolicy(for: webView, navigationAction: navigationAction, completion: completion)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        let completion = OnceCompletion<WKNavigationResponsePolicy>(fallback: .cancel, handler: decisionHandler)
        guard let engine else {
            completion.cancel()
            return
        }
        engine.handleDecidePolicyForResponse(navigationResponse, completion: completion)
    }

    func webView(
        _ webView: WKWebView,
        navigationAction: WKNavigationAction,
        didBecome download: WKDownload
    ) {
        engine?.handleDownloadStarted(download, from: webView)
    }

    func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        engine?.handleDownloadStarted(download, from: webView)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        engine?.handleDidStartProvisionalNavigation(for: webView)
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        engine?.handleDidReceiveServerRedirect(for: webView)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        engine?.handleDidCommitNavigation(for: webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        engine?.handleDidFinishNavigation(for: webView)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        engine?.handleNavigationFailure(for: webView, error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        engine?.handleNavigationFailure(for: webView, error: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        engine?.handleWebContentProcessDidTerminate(for: webView)
    }

    // MARK: WKUIDelegate

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        engine?.handleCreatePopupWebView(
            openerWebView: webView,
            configuration: configuration,
            navigationAction: navigationAction
        )
    }

    func webViewDidClose(_ webView: WKWebView) {
        engine?.handleWebViewDidClose(webView)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor () -> Void
    ) {
        let completion = OnceCompletion<Void>(fallback: (), handler: completionHandler)
        guard let engine else {
            completion.cancel()
            return
        }
        engine.handleJavaScriptAlert(webView: webView, message: message, frame: frame, completion: completion)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @Sendable (Bool) -> Void
    ) {
        let completion = OnceCompletion<Bool>(fallback: false, handler: completionHandler)
        guard let engine else {
            completion.cancel()
            return
        }
        engine.handleJavaScriptConfirm(webView: webView, message: message, frame: frame, completion: completion)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (String?) -> Void
    ) {
        let completion = OnceCompletion<String?>(fallback: nil, handler: completionHandler)
        guard let engine else {
            completion.cancel()
            return
        }
        engine.handleJavaScriptTextInput(
            webView: webView,
            prompt: prompt,
            defaultText: defaultText,
            frame: frame,
            completion: completion
        )
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        // Deny camera and microphone capture by default per SECURITY.md.
        let completion = OnceCompletion<WKPermissionDecision>(fallback: .deny, handler: decisionHandler)
        completion.complete(with: .deny)
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor ([URL]?) -> Void
    ) {
        let completion = OnceCompletion<[URL]?>(fallback: nil, handler: completionHandler)
        guard let engine else {
            completion.cancel()
            return
        }
        engine.handleFileUploadRequest(
            for: engine.lookupTabID(for: webView),
            allowsMultipleSelection: parameters.allowsMultipleSelection,
            allowsDirectories: parameters.allowsDirectories,
            completion: completion
        )
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10.0, Double(places))
        return (self * factor).rounded() / factor
    }
}
