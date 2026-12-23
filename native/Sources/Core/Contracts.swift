import Foundation
import WebKit

// MARK: - URL Resolution Contract (Contract A & Security)

public protocol URLResolving: Sendable {
    func resolve(_ rawInput: String, searchConfig: SearchProviderConfig) -> NavigationInputResolution
    func validateCustomSearchTemplate(_ template: String) -> Bool
    func displayDomain(for url: URL?) -> String
    func displayURLString(for url: URL?) -> String
}

// MARK: - WebView Registry & Lifecycle Contract (Contract A & Privacy)

@MainActor
public protocol WebViewRegistryManaging: AnyObject {
    var liveWebViewCount: Int { get }
    var trackedPersistentStoreIdentifiers: Set<UUID> { get }
    func dataStore(for identity: BrowsingIdentity) -> WKWebsiteDataStore
    func existingWebView(for tabID: UUID) -> WKWebView?
    func webView(for tab: BrowserTab, inheritedConfiguration: WKWebViewConfiguration?) -> WKWebView
    func removeWebView(for tabID: UUID)
    func destroyPrivateSession(_ sessionID: UUID) async
    func clearWebsiteData(for identity: BrowsingIdentity) async
    func removeAllTrackedPersistentStores() async
    func loadCount(for tabID: UUID) -> Int
    func recordCommittedLoad(for tabID: UUID)
}

// MARK: - Command Palette Search Contract (Phase 2 & Phase 3)

public protocol CommandSearching: Sendable {
    func search(
        query: String,
        openTabs: [BrowserTab],
        favorites: [FavoriteSlot],
        bookmarks: [BookmarkRecord],
        history: [HistoryRecord],
        activeIdentity: BrowsingIdentity,
        openInNewTab: Bool,
        searchConfig: SearchProviderConfig
    ) -> [CommandPaletteItem]
}

// MARK: - Persistence & Storage Contract (Contract B, Phase 3)

public protocol BrowserStorageManaging: Sendable {
    var recoveryNotice: DatabaseRecoveryNotice? { get async }
    var availabilityState: StorageAvailabilityState { get async }

    func loadSessionSnapshot() async throws -> SessionSnapshot?
    func saveSessionSnapshot(_ snapshot: SessionSnapshot) async throws

    func recordHistoryVisit(spaceID: UUID, url: String, title: String, visitedAt: Date) async throws
    func updateHistoryTitle(spaceID: UUID, url: String, title: String) async throws
    func listRecentHistory(spaceID: UUID, limit: Int) async throws -> [HistoryRecord]
    func searchHistory(spaceID: UUID, query: String, limit: Int) async throws -> [HistoryRecord]

    func upsertBookmark(_ bookmark: BookmarkRecord) async throws -> BookmarkRecord
    func deleteBookmark(id: Int64, spaceID: UUID) async throws
    func deleteBookmarkByURL(spaceID: UUID, url: String) async throws
    func listBookmarks(spaceID: UUID) async throws -> [BookmarkRecord]
    func listStartFavorites(spaceID: UUID) async throws -> [BookmarkRecord]
    func saveStartFavorites(spaceID: UUID, slots: [FavoriteSlot]) async throws
    func searchBookmarks(spaceID: UUID, query: String, limit: Int) async throws -> [BookmarkRecord]

    func upsertDownload(_ download: DownloadRecord) async throws
    func listDownloads(spaceID: UUID) async throws -> [DownloadRecord]
    func deleteDownload(id: UUID) async throws

    func clearSpaceData(spaceID: UUID, scope: DataClearingScope) async throws
    func clearAllNormalData(scope: DataClearingScope) async throws

    func initializeStorageIfNeeded() async -> StorageAvailabilityState
    func retryStorageInitialization() async -> StorageAvailabilityState
    func closeStorage() async throws
}

public extension BrowserStorageManaging {
    var availabilityState: StorageAvailabilityState {
        get async {
            if let notice = await recoveryNotice {
                return .recovered(notice)
            }
            return .ready
        }
    }

    func initializeStorageIfNeeded() async -> StorageAvailabilityState {
        await availabilityState
    }

    func retryStorageInitialization() async -> StorageAvailabilityState {
        await availabilityState
    }

    func closeStorage() async throws {}

    func updateHistoryTitle(spaceID: UUID, url: String, title: String) async throws {}

    func clearSpaceData(spaceID: UUID, clearHistory: Bool, clearDownloads: Bool) async throws {
        try await clearSpaceData(
            spaceID: spaceID,
            scope: DataClearingScope(
                clearHistory: clearHistory,
                clearSiteData: false,
                clearDownloads: clearDownloads,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
    }

    func clearAllNormalData() async throws {
        try await clearAllNormalData(
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: true,
                clearDownloads: true,
                clearBookmarksAndFavorites: true,
                clearSavedTabsAndPins: true
            )
        )
    }
}

// MARK: - Download Filename & Save Panel Policy Contract (Phase 3)

public protocol DownloadDestinationChoosing: Sendable {
    @MainActor
    func chooseDestination(suggestedFilename: String, isPrivate: Bool) async -> URL?
}

public protocol FileUploadChoosing: Sendable {
    @MainActor
    func chooseFiles(allowsMultipleSelection: Bool, allowsDirectories: Bool) async -> [URL]?
}

// MARK: - In-Memory No-Op Storage Adapter (Strictly for Isolated Automated Tests — Never Used in Production)

public actor NoOpBrowserStorage: BrowserStorageManaging {
    public init() {}

    public var recoveryNotice: DatabaseRecoveryNotice? { nil }
    public var availabilityState: StorageAvailabilityState { .ready }

    public func loadSessionSnapshot() async throws -> SessionSnapshot? { nil }
    public func saveSessionSnapshot(_ snapshot: SessionSnapshot) async throws {}

    public func recordHistoryVisit(spaceID: UUID, url: String, title: String, visitedAt: Date) async throws {}
    public func updateHistoryTitle(spaceID: UUID, url: String, title: String) async throws {}
    public func listRecentHistory(spaceID: UUID, limit: Int) async throws -> [HistoryRecord] { [] }
    public func searchHistory(spaceID: UUID, query: String, limit: Int) async throws -> [HistoryRecord] { [] }

    public func upsertBookmark(_ bookmark: BookmarkRecord) async throws -> BookmarkRecord { bookmark }
    public func deleteBookmark(id: Int64, spaceID: UUID) async throws {}
    public func deleteBookmarkByURL(spaceID: UUID, url: String) async throws {}
    public func listBookmarks(spaceID: UUID) async throws -> [BookmarkRecord] { [] }
    public func listStartFavorites(spaceID: UUID) async throws -> [BookmarkRecord] { [] }
    public func saveStartFavorites(spaceID: UUID, slots: [FavoriteSlot]) async throws {}
    public func searchBookmarks(spaceID: UUID, query: String, limit: Int) async throws -> [BookmarkRecord] { [] }

    public func upsertDownload(_ download: DownloadRecord) async throws {}
    public func listDownloads(spaceID: UUID) async throws -> [DownloadRecord] { [] }
    public func deleteDownload(id: UUID) async throws {}

    public func clearSpaceData(spaceID: UUID, scope: DataClearingScope) async throws {}
    public func clearAllNormalData(scope: DataClearingScope) async throws {}
}
