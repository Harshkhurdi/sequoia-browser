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
    func removePersistentStore(forSpace spaceID: UUID) async
    func removeAllTrackedPersistentStores() async
    func applyContentRuleList(_ ruleList: WKContentRuleList?, to tabID: UUID)
    func loadCount(for tabID: UUID) -> Int
    func recordCommittedLoad(for tabID: UUID)
}

public extension WebViewRegistryManaging {
    func removePersistentStore(forSpace spaceID: UUID) async {
        await clearWebsiteData(for: .space(spaceID))
    }

    func applyContentRuleList(_ ruleList: WKContentRuleList?, to tabID: UUID) {}
}

// MARK: - Content Blocking Contract (Phase 4)

@MainActor
public protocol ContentBlockingManaging: AnyObject {
    var status: ContentBlockerStatus { get }
    var compiledRuleList: WKContentRuleList? { get }
    var activeRuleSummary: ContentBlockerRuleSummary? { get }
    func prepareIfNeeded() async -> ContentBlockerStatus
    func retryCompilation() async -> ContentBlockerStatus
    func invalidateAndRemoveCompiledLists() async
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

    func upsertSiteException(_ exception: SiteProtectionException) async throws
    func deleteSiteException(spaceID: UUID, host: String) async throws
    func listSiteExceptions(spaceID: UUID) async throws -> [SiteProtectionException]

    func upsertSpace(_ space: BrowserSpace) async throws
    func deleteSpace(spaceID: UUID, fallbackActiveSpaceID: UUID) async throws
    func spaceDataCounts(spaceID: UUID) async throws -> (bookmarkCount: Int, historyCount: Int, downloadCount: Int, exceptionCount: Int)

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

    func upsertSiteException(_ exception: SiteProtectionException) async throws {}
    func deleteSiteException(spaceID: UUID, host: String) async throws {}
    func listSiteExceptions(spaceID: UUID) async throws -> [SiteProtectionException] { [] }
    func upsertSpace(_ space: BrowserSpace) async throws {}
    func deleteSpace(spaceID: UUID, fallbackActiveSpaceID: UUID) async throws {}
    func spaceDataCounts(spaceID: UUID) async throws -> (bookmarkCount: Int, historyCount: Int, downloadCount: Int, exceptionCount: Int) {
        (0, 0, 0, 0)
    }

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
    public func upsertSiteException(_ exception: SiteProtectionException) async throws {}
    public func deleteSiteException(spaceID: UUID, host: String) async throws {}
    public func listSiteExceptions(spaceID: UUID) async throws -> [SiteProtectionException] { [] }
    public func upsertSpace(_ space: BrowserSpace) async throws {}
    public func deleteSpace(spaceID: UUID, fallbackActiveSpaceID: UUID) async throws {}
    public func spaceDataCounts(spaceID: UUID) async throws -> (bookmarkCount: Int, historyCount: Int, downloadCount: Int, exceptionCount: Int) {
        (0, 0, 0, 0)
    }
}

/// No-op content blocker double for isolated tests that do not exercise real WebKit rule compilation.
@MainActor
public final class NoOpContentBlocker: ContentBlockingManaging {
    public var status: ContentBlockerStatus
    public var compiledRuleList: WKContentRuleList? { nil }
    public var activeRuleSummary: ContentBlockerRuleSummary? { nil }

    public init(status: ContentBlockerStatus = .disabled) {
        self.status = status
    }

    public func prepareIfNeeded() async -> ContentBlockerStatus { status }
    public func retryCompilation() async -> ContentBlockerStatus { status }
    public func invalidateAndRemoveCompiledLists() async {}
}

// MARK: - Phase 5 Music & Web Media Bridge Contracts (Contract C)

@MainActor
public protocol WebMediaCommandDispatching: AnyObject {
    func sendMediaCommand(_ command: MediaBridgeCommand, to tabID: UUID)
}

@MainActor
public protocol MusicPlaybackControlling: AnyObject {
    var activeSource: MusicSourceKind { get }
    var isPlaying: Bool { get }
    var isMuted: Bool { get }
    var volume: Double { get }
    var currentTimeSeconds: Double { get }
    var durationSeconds: Double? { get }
    var isIndefiniteStream: Bool { get }
    var displayTitle: String { get }
    var displayArtist: String { get }
    var displayAlbum: String { get }
    var displaySourceSubtitle: String { get }
    var activeAmbientPreset: AmbientPreset { get }
    var activeAmbientPresetIndex: Int { get }
    var activeLocalTrack: LocalAudioTrack? { get }
    var activeWebMedia: WebMediaSnapshot? { get }
    var localTracks: [LocalAudioTrack] { get }
    var lastPlaybackError: String? { get }
    var isNowPlayingPublished: Bool { get }

    func togglePlayPause()
    func nextTrack()
    func previousTrack()
    func seek(to seconds: Double)
    func setVolume(_ volume: Double)
    func toggleMute()
    func selectAmbientPreset(index: Int)
    func selectLocalTrack(id: UUID)
    func selectWebMediaTab(tabID: UUID)
    func addLocalAudioFiles(urls: [URL]) async
    func removeLocalTrack(id: UUID)
    func handleWebMediaSnapshot(_ snapshot: WebMediaSnapshot)
    func clearWebMedia(for tabID: UUID)
    func shutdown()
}
