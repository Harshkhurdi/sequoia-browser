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

    /// Surfaces storage initialization, recovery, or degraded temporary-session status (A03/A21/A30).
    public private(set) var storageAvailabilityState: StorageAvailabilityState

    /// Explicit session restoration lifecycle state guarding against overwriting unread data (A69).
    public private(set) var sessionRestoreStatus: SessionRestoreStatus

    /// True when normal-Space session mutations have occurred since the last successful flush (A67/A73).
    public private(set) var hasUnsavedNormalSessionChanges: Bool = false

    /// Surfaces database corruption recovery information from Phase 3 GRDB storage when present.
    public var databaseRecoveryNotice: DatabaseRecoveryNotice?

    /// Surfaces the most recent non-cancelled persistence failure (A10/A62).
    public var lastPersistenceError: String?

    /// Pending tab ID awaiting explicit user confirmation to promote into a cross-Space `GlobalPin` (A12).
    public var pendingSharePinConfirmationTabID: UUID?

    /// Honest audio-control availability flag prior to Phase 5 (A28).
    public var isTabAudioControlAvailable: Bool { false }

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

    private struct ScopedWriteToken: Sendable, Equatable {
        let category: PersistenceWriteCategory
        let spaceID: UUID?
        let globalGeneration: UInt64
        let spaceGeneration: UInt64
    }

    @ObservationIgnored
    private var pendingSessionSaveTask: Task<Void, Never>?

    @ObservationIgnored
    private var lastPersistenceTask: Task<Void, Never>?

    @ObservationIgnored
    private var pendingPersistenceCount: Int = 0

    @ObservationIgnored
    private var isCapturingFlushErrors: Bool = false

    private struct UnresolvedPersistenceEntry {
        let key: String
        let token: ScopedWriteToken
        let reason: String
        let retryOperation: @Sendable () async throws -> Void
    }

    @ObservationIgnored
    private var flushCapturedErrors: [String] = []

    @ObservationIgnored
    private var unresolvedPersistenceFailures: [String: UnresolvedPersistenceEntry] = [:]

    public var hasUnresolvedPersistenceFailures: Bool {
        !unresolvedPersistenceFailures.isEmpty || downloadManager.hasUnresolvedPersistenceFailures
    }

    @ObservationIgnored
    private var globalWriteGenByCategory: [PersistenceWriteCategory: UInt64] = [:]

    @ObservationIgnored
    private var spaceWriteGenByCategory: [PersistenceWriteCategory: [UUID: UInt64]] = [:]

    @ObservationIgnored
    private var metadataRefreshGeneration: UInt64 = 0

    @ObservationIgnored
    private var hasBootstrappedSession = false

    @ObservationIgnored
    private var hasCompletedInitialRestore = false

    @ObservationIgnored
    private var inFlightBootstrapTask: Task<Void, Never>?

    @ObservationIgnored
    private var userTouchedTabIDsBeforeRestore: Set<UUID> = []

    @ObservationIgnored
    private var userSelectedSpaceBeforeRestore: UUID?

    @ObservationIgnored
    private var userPerformedPreRestoreActivity = false

    @ObservationIgnored
    private var lastRecordedHistoryURLByTab: [UUID: String] = [:]

    @ObservationIgnored
    private var bookmarksCacheBySpace: [UUID: [BookmarkRecord]] = [:]

    @ObservationIgnored
    private var historyCacheBySpace: [UUID: [HistoryRecord]] = [:]

    public init(
        runtime: RuntimeEnvironment = RuntimeEnvironment.detect(),
        tabStore: TabStore? = nil,
        registry: WebViewRegistryManaging? = nil,
        urlResolver: URLResolving = URLResolver(),
        commandSearch: CommandSearching = CommandSearchEngine(),
        storage: BrowserStorageManaging = NoOpBrowserStorage(),
        destinationChooser: DownloadDestinationChoosing? = nil,
        fileUploadChooser: FileUploadChoosing? = nil,
        settings: BrowserSettings = .default,
        initialStorageState: StorageAvailabilityState? = nil
    ) {
        let resolvedTabStore = tabStore ?? TabStore(
            spaces: runtime.isDisposableProfile
                ? BrowserSpace.makeDisposableTestSeeds()
                : BrowserSpace.defaultSeeds
        )
        let resolvedRegistry = registry ?? WebViewRegistry(runtime: runtime)
        let resolvedStorageState: StorageAvailabilityState
        if let initialStorageState {
            resolvedStorageState = initialStorageState
        } else if String(describing: type(of: storage)).contains("ManagedBrowserStorage") {
            resolvedStorageState = .initializing
        } else {
            resolvedStorageState = .ready
        }

        var initialFavorites: [UUID: [FavoriteSlot]] = [:]
        for space in resolvedTabStore.spaces {
            initialFavorites[space.id] = FavoriteSlot.emptySlots(for: space.id)
        }

        self.runtime = runtime
        self.tabStore = resolvedTabStore
        self.registry = resolvedRegistry
        self.urlResolver = urlResolver
        self.commandSearch = commandSearch
        self.storage = storage
        self.storageAvailabilityState = resolvedStorageState
        self.sessionRestoreStatus = (resolvedStorageState == .initializing) ? .notStarted : .emptyInitial
        self.downloadManager = DownloadManager(
            storage: storage,
            destinationChooser: destinationChooser,
            runtime: runtime
        )
        self.fileUploadChooser = fileUploadChooser ?? SystemFileUploadChooser(runtime: runtime)
        self.settings = settings
        self.favoritesBySpace = initialFavorites
        self.delegateCoordinator = WebKitDelegateCoordinator(engine: self)
        self.downloadManager.onPersistenceError = { [weak self] message in
            self?.lastPersistenceError = message
        }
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
    public var hasActivePrivateSession: Bool { tabStore.hasActivePrivateSession }
    public var privateTabCount: Int { tabStore.privateTabCount }
    public var lastDownloadActionError: DownloadActionError? { downloadManager.lastActionError }

    public var canOpenActivePageExternally: Bool {
        !activeTab.isStartPage && PrivacyBoundary.isSafeForExternalBrowserHandoff(url: activeTab.url)
    }

    /// One-shot async storage initialization and session restoration (A03/A21/A30/A69/A70).
    /// Gates early session writes until restoration finishes and preserves any pre-restore user activity.
    public func bootstrapStorageAndRestoreSession() async {
        if let inFlight = inFlightBootstrapTask {
            await inFlight.value
            return
        }
        guard !hasBootstrappedSession else { return }
        hasBootstrappedSession = true

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let state = await self.storage.initializeStorageIfNeeded()
            self.storageAvailabilityState = state
            self.databaseRecoveryNotice = state.recoveryNotice

            if state.isPersistent {
                await self.restoreSession()
            } else {
                await self.refreshSpaceMetadata()
            }
        }
        inFlightBootstrapTask = task
        await task.value
        inFlightBootstrapTask = nil
    }

    public func retryStorageInitialization() async {
        if let inFlight = inFlightBootstrapTask {
            await inFlight.value
        }

        let state = await storage.retryStorageInitialization()
        storageAvailabilityState = state
        databaseRecoveryNotice = state.recoveryNotice

        if state.isPersistent {
            lastPersistenceError = nil
            let hadTemporaryActivity = userPerformedPreRestoreActivity || hasUnsavedNormalSessionChanges
            if !hasCompletedInitialRestore {
                await restoreSession()
                if sessionRestoreStatus.allowsSessionOverwrite && (hadTemporaryActivity || hasUnsavedNormalSessionChanges) {
                    await persistSessionNow()
                }
            } else {
                await persistSessionNow()
                await refreshSpaceMetadata()
            }
        }
    }

    // MARK: - Explicit Shutdown & Bounded Termination Flush (A67 / A73)

    /// Flushes pending normal persistence writes within a bounded timeout and reports the exact
    /// outcome honestly so app termination can warn the user instead of silently dropping writes.
    public func prepareForTermination(timeoutSeconds: TimeInterval = 5.0) async -> TerminationFlushReport {
        let deadline = Date().addingTimeInterval(max(0.05, timeoutSeconds))
        let remainingSeconds: () -> TimeInterval = {
            max(0.0, deadline.timeIntervalSinceNow)
        }

        if let bootstrap = inFlightBootstrapTask {
            let bootstrapResult = await awaitWithTimeout(seconds: remainingSeconds()) {
                await bootstrap.value
                return []
            }
            if !bootstrapResult.completed {
                let remaining = max(1, pendingPersistenceCount + downloadManager.pendingPersistenceOperationCount)
                return TerminationFlushReport(
                    outcome: .timedOut(pendingCount: remaining),
                    pendingOperationsRemaining: remaining
                )
            }
        }

        if case .degradedTemporary(_, let reason, _) = storageAvailabilityState,
           hasUnsavedNormalSessionChanges
        {
            return TerminationFlushReport(
                outcome: .degradedStorage(reason: reason),
                pendingOperationsRemaining: max(1, pendingPersistenceCount + downloadManager.pendingPersistenceOperationCount)
            )
        }

        pendingSessionSaveTask?.cancel()
        pendingSessionSaveTask = nil

        flushCapturedErrors.removeAll()
        isCapturingFlushErrors = true
        defer { isCapturingFlushErrors = false }

        let waitResult = await awaitWithTimeout(seconds: remainingSeconds()) { [weak self] in
            guard let self else { return [] }
            if let task = self.lastPersistenceTask {
                await task.value
            }

            // A80: Retry all still-current unresolved pre-termination engine write failures
            // (pruning any whose scoped generation was invalidated by explicit clearing).
            self.unresolvedPersistenceFailures = self.unresolvedPersistenceFailures.filter {
                self.isWriteTokenCurrent($0.value.token)
            }

            var collectedErrors: [String] = []
            let pendingEntries = Array(self.unresolvedPersistenceFailures)
            for (key, entry) in pendingEntries {
                guard self.isWriteTokenCurrent(entry.token) else {
                    self.unresolvedPersistenceFailures.removeValue(forKey: key)
                    continue
                }
                do {
                    try await entry.retryOperation()
                    self.unresolvedPersistenceFailures.removeValue(forKey: key)
                } catch is CancellationError {
                    collectedErrors.append("Persistence retry was cancelled.")
                } catch {
                    let message = error.localizedDescription
                    self.unresolvedPersistenceFailures[key] = UnresolvedPersistenceEntry(
                        key: entry.key,
                        token: entry.token,
                        reason: message,
                        retryOperation: entry.retryOperation
                    )
                    collectedErrors.append(message)
                }
            }

            // A80: Retry unresolved download persistence failures cleanly without resurrecting cleared downloads.
            let downloadErrors = await self.downloadManager.retryUnresolvedPersistenceFailuresCapturingErrors()
            for err in downloadErrors where !collectedErrors.contains(err) {
                collectedErrors.append(err)
            }

            // Save final normal session snapshot when persistent and restore status allows overwrite.
            if self.storageAvailabilityState.isPersistent && self.sessionRestoreStatus.allowsSessionOverwrite {
                let snapshot = self.makeSessionSnapshot()
                let sessionToken = self.captureWriteToken(category: .sessionSnapshot, spaceID: nil)
                let storage = self.storage
                do {
                    try await storage.saveSessionSnapshot(snapshot)
                    self.unresolvedPersistenceFailures.removeValue(forKey: "session")
                } catch is CancellationError {
                    collectedErrors.append("Session snapshot save was cancelled.")
                } catch {
                    let message = error.localizedDescription
                    self.lastPersistenceError = message
                    self.unresolvedPersistenceFailures["session"] = UnresolvedPersistenceEntry(
                        key: "session",
                        token: sessionToken,
                        reason: message,
                        retryOperation: {
                            try await storage.saveSessionSnapshot(snapshot)
                        }
                    )
                    if !collectedErrors.contains(message) {
                        collectedErrors.append(message)
                    }
                }
            }

            for err in self.flushCapturedErrors where !collectedErrors.contains(err) {
                if self.hasUnresolvedPersistenceFailures {
                    collectedErrors.append(err)
                }
            }
            return collectedErrors
        }

        if !waitResult.completed {
            let remaining = max(
                1,
                pendingPersistenceCount
                    + downloadManager.pendingPersistenceOperationCount
                    + unresolvedPersistenceFailures.count
            )
            return TerminationFlushReport(
                outcome: .timedOut(pendingCount: remaining),
                pendingOperationsRemaining: remaining
            )
        }

        if !waitResult.errors.isEmpty || hasUnresolvedPersistenceFailures {
            let reasons = waitResult.errors.isEmpty
                ? Array(unresolvedPersistenceFailures.values.map(\.reason))
                : waitResult.errors
            return TerminationFlushReport(
                outcome: .failed(reasons: reasons),
                pendingOperationsRemaining: max(
                    1,
                    pendingPersistenceCount
                        + downloadManager.pendingPersistenceOperationCount
                        + unresolvedPersistenceFailures.count
                )
            )
        }

        hasUnsavedNormalSessionChanges = false
        lastPersistenceError = nil
        return TerminationFlushReport(outcome: .succeeded, pendingOperationsRemaining: 0)
    }

    public func discardUnresolvedPersistenceFailures() {
        unresolvedPersistenceFailures.removeAll()
        downloadManager.discardUnresolvedPersistenceFailures()
        lastPersistenceError = nil
        hasUnsavedNormalSessionChanges = false
    }

    /// A84: Tears down live WebViews, removes disposable profile stores if in `.isolatedProfile`,
    /// and closes SQLite storage within a bounded timeout, surfacing errors/timeouts honestly.
    @discardableResult
    public func closeStorageForTermination(timeoutSeconds: TimeInterval = 3.0) async -> TerminationFlushReport {
        pendingSessionSaveTask?.cancel()
        pendingSessionSaveTask = nil
        inFlightBootstrapTask?.cancel()
        inFlightBootstrapTask = nil
        downloadManager.cancelAllActiveDownloads()

        for tab in tabStore.tabs {
            teardownTabResources(for: tab.id)
        }

        if case .isolatedProfile = runtime.mode {
            await registry.removeAllTrackedPersistentStores()
        }

        let storage = self.storage
        let closeResult = await awaitWithTimeout(seconds: timeoutSeconds) {
            do {
                try await storage.closeStorage()
                return []
            } catch {
                return [error.localizedDescription]
            }
        }

        if !closeResult.completed {
            return TerminationFlushReport(
                outcome: .timedOut(pendingCount: 1),
                pendingOperationsRemaining: 1
            )
        }
        if !closeResult.errors.isEmpty {
            return TerminationFlushReport(
                outcome: .failed(reasons: closeResult.errors),
                pendingOperationsRemaining: 1
            )
        }
        return TerminationFlushReport(outcome: .succeeded, pendingOperationsRemaining: 0)
    }

    public func shutdownAndCloseStorage() async {
        _ = await prepareForTermination(timeoutSeconds: 2.0)
        _ = await closeStorageForTermination(timeoutSeconds: 2.0)
    }

    private func awaitWithTimeout(
        seconds: TimeInterval,
        operation: @escaping @MainActor () async -> [String]
    ) async -> (completed: Bool, errors: [String]) {
        guard seconds > 0 else {
            return (false, [])
        }
        return await withCheckedContinuation { continuation in
            var resumed = false
            var timerTask: Task<Void, Never>?

            Task { @MainActor in
                let errors = await operation()
                if !resumed {
                    resumed = true
                    timerTask?.cancel()
                    continuation.resume(returning: (true, errors))
                }
            }

            timerTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(max(0.01, seconds)))
                if !resumed {
                    resumed = true
                    continuation.resume(returning: (false, []))
                }
            }
        }
    }

    public func dismissDownloadActionError() {
        downloadManager.dismissActionError()
    }

    /// Opens the active page in Safari or the user's default browser after verifying it is safe
    /// (refuses transient auth-secret callback URLs per A48 / SECURITY.md).
    @discardableResult
    public func openActivePageInExternalBrowser(preferSafari: Bool = true) -> Bool {
        guard !activeTab.isStartPage, let url = activeTab.url else {
            return false
        }
        guard PrivacyBoundary.isSafeForExternalBrowserHandoff(url: url) else {
            if PrivacyBoundary.containsAuthSecret(in: url) {
                lastRejectionNotice = .authSecretNotPersistable
            }
            return false
        }
        guard !runtime.isRunningTests else {
            return true
        }

        if preferSafari,
           let safariURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")
        {
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([url], withApplicationAt: safariURL, configuration: config)
            return true
        }
        return NSWorkspace.shared.open(url)
    }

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
            guard PrivacyBoundary.isEligibleForPersistence(url: validatedURL) else {
                lastRejectionNotice = .authSecretNotPersistable
                return
            }
            lastRejectionNotice = nil
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty
                ? urlResolver.displayDomain(for: validatedURL)
                : trimmedTitle
            let sanitizedTitle = PrivacyBoundary.sanitizedTitle(resolvedTitle, fallbackURL: validatedURL)
            slots[slotIndex] = FavoriteSlot(
                slotIndex: slotIndex,
                spaceID: targetSpaceID,
                title: sanitizedTitle,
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
            limit: 25
        )) ?? []
        async let dbHistoryTask: [HistoryRecord] = (try? await storage.searchHistory(
            spaceID: spaceID,
            query: trimmed,
            limit: 25
        )) ?? []

        let (dbBookmarks, dbHistory) = await (dbBookmarksTask, dbHistoryTask)
        guard !Task.isCancelled else {
            return []
        }

        // A75: Keep merge strictly bounded so 1,000+ bookmarks & 10,000+ history stay fast per keystroke.
        var mergedBookmarks = dbBookmarks
        var seenBookmarkURLs = Set(mergedBookmarks.map(\.url))
        for record in bookmarksForActiveSpace.prefix(50) where seenBookmarkURLs.insert(record.url).inserted {
            mergedBookmarks.append(record)
        }

        var mergedHistory = dbHistory
        var seenHistoryURLs = Set(mergedHistory.map(\.url))
        let fallbackHistoryCap = dbHistory.isEmpty ? 50 : 20
        for record in recentHistoryForActiveSpace.prefix(fallbackHistoryCap)
        where seenHistoryURLs.insert(record.url).inserted
        {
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

    // MARK: - Downloads Facade (Phase 3 / A23 / A27)

    public var downloads: [DownloadRecord] {
        downloadManager.downloads(for: activeTab.identity)
    }

    public var hasActiveDownloads: Bool {
        downloadManager.hasActiveDownloads(for: activeTab.identity)
    }

    public func cancelDownload(id: UUID) {
        downloadManager.cancelDownload(id: id)
    }

    public func removeDownloadRecord(id: UUID) {
        downloadManager.removeDownloadRecord(id: id)
    }

    @discardableResult
    public func openDownloadedFileExplicitly(id: UUID) -> Result<Void, DownloadActionError> {
        downloadManager.openDownloadedFileExplicitly(id: id)
    }

    @discardableResult
    public func openDownloadedFile(id: UUID) -> Result<Void, DownloadActionError> {
        openDownloadedFileExplicitly(id: id)
    }

    @discardableResult
    public func revealDownloadedFileInFinder(id: UUID) -> Result<Void, DownloadActionError> {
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

        let expectedTabID = activeTabID
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = findState.caseSensitive
        config.wraps = true

        webView.find(query, configuration: config) { [weak self, weak webView] result in
            Task { @MainActor [weak self, weak webView] in
                guard let self,
                      self.findGeneration == generation,
                      self.activeTabID == expectedTabID,
                      let webView,
                      self.activeWebView === webView
                else {
                    return
                }
                self.findState.matchFound = result.matchFound
            }
        }
    }

    private func resetTransientTabState(dismissFindBar shouldDismissFindBar: Bool) {
        if shouldDismissFindBar {
            dismissFindBar()
        } else {
            findGeneration &+= 1
        }
        lastRejectionNotice = nil
        lastPopupBlockedNotice = nil
    }

    // MARK: - Bookmarks & Space Metadata Persistence (Normal Spaces Only)

    public var isCurrentTabBookmarked: Bool {
        guard !activeTab.isPrivate, !activeTab.isStartPage, let urlString = activeTab.url?.absoluteString else {
            return false
        }
        return bookmarksForActiveSpace.contains(where: { $0.url == urlString })
    }

    public func toggleBookmarkForCurrentTab() {
        guard !activeTab.isPrivate,
              !activeTab.isStartPage,
              let spaceID = activeTab.identity.spaceID,
              let url = activeTab.url
        else {
            return
        }

        let urlString = url.absoluteString
        let storage = self.storage

        if bookmarksForActiveSpace.contains(where: { $0.url == urlString }) {
            bookmarksForActiveSpace.removeAll(where: { $0.url == urlString })
            bookmarksCacheBySpace[spaceID] = bookmarksForActiveSpace
            enqueuePersistenceWrite(
                category: .bookmarksAndFavorites,
                spaceID: spaceID,
                failureKey: "bookmark:\(spaceID.uuidString):\(urlString)"
            ) { [weak self] in
                try await storage.deleteBookmarkByURL(spaceID: spaceID, url: urlString)
                await self?.refreshBookmarksAndFavorites(for: spaceID)
            }
        } else {
            guard PrivacyBoundary.isEligibleForPersistence(url: url) else {
                lastRejectionNotice = .authSecretNotPersistable
                return
            }
            let rawTitle = activeTab.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? urlResolver.displayDomain(for: url)
                : activeTab.title
            let cleanTitle = PrivacyBoundary.sanitizedTitle(rawTitle, fallbackURL: url)
            let record = BookmarkRecord(
                spaceID: spaceID,
                title: cleanTitle,
                url: urlString,
                isStartFavorite: false,
                sortOrder: bookmarksForActiveSpace.count
            )
            bookmarksForActiveSpace.append(record)
            bookmarksCacheBySpace[spaceID] = bookmarksForActiveSpace
            enqueuePersistenceWrite(
                category: .bookmarksAndFavorites,
                spaceID: spaceID,
                failureKey: "bookmark:\(spaceID.uuidString):\(urlString)"
            ) { [weak self] in
                _ = try await storage.upsertBookmark(record)
                await self?.refreshBookmarksAndFavorites(for: spaceID)
            }
        }
    }

    public func removeBookmark(id: Int64) {
        guard !activeTab.isPrivate, let spaceID = activeTab.identity.spaceID else { return }
        bookmarksForActiveSpace.removeAll(where: { $0.id == id })
        bookmarksCacheBySpace[spaceID] = bookmarksForActiveSpace
        let storage = self.storage
        enqueuePersistenceWrite(
            category: .bookmarksAndFavorites,
            spaceID: spaceID,
            failureKey: "bookmark-id:\(spaceID.uuidString):\(id)"
        ) { [weak self] in
            try await storage.deleteBookmark(id: id, spaceID: spaceID)
            await self?.refreshBookmarksAndFavorites(for: spaceID)
        }
    }

    public func refreshSpaceMetadata() async {
        metadataRefreshGeneration &+= 1
        let expectedGeneration = metadataRefreshGeneration
        let spaceID = activeSpaceID

        await refreshBookmarksAndFavorites(for: spaceID, expectedGeneration: expectedGeneration)
        let recent = (try? await storage.listRecentHistory(spaceID: spaceID, limit: 100)) ?? []
        historyCacheBySpace[spaceID] = recent
        if activeSpaceID == spaceID && metadataRefreshGeneration == expectedGeneration {
            recentHistoryForActiveSpace = recent
        }
        await downloadManager.loadNormalDownloads(for: spaceID)
    }

    /// Strict throwing metadata refresh used after destructive clearing so read failures are
    /// reported honestly in `DataClearingResult` instead of swallowed (A72).
    private func refreshSpaceMetadataStrict(for spaceID: UUID) async throws {
        metadataRefreshGeneration &+= 1
        let expectedGeneration = metadataRefreshGeneration

        let bookmarks = try await storage.listBookmarks(spaceID: spaceID)
        let startFavorites = try await storage.listStartFavorites(spaceID: spaceID)
        let recent = try await storage.listRecentHistory(spaceID: spaceID, limit: 100)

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
        bookmarksCacheBySpace[spaceID] = bookmarks
        historyCacheBySpace[spaceID] = recent

        if activeSpaceID == spaceID && metadataRefreshGeneration == expectedGeneration {
            bookmarksForActiveSpace = bookmarks
            recentHistoryForActiveSpace = recent
        }
        await downloadManager.loadNormalDownloads(for: spaceID)
    }

    private func refreshBookmarksAndFavorites(
        for spaceID: UUID,
        expectedGeneration: UInt64? = nil
    ) async {
        let generation = expectedGeneration ?? metadataRefreshGeneration
        let bookmarks = (try? await storage.listBookmarks(spaceID: spaceID)) ?? []
        let startFavorites = (try? await storage.listStartFavorites(spaceID: spaceID)) ?? []

        // A19: Always rebuild all 6 FavoriteSlots from authoritative storage even when empty.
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
        bookmarksCacheBySpace[spaceID] = bookmarks

        if activeSpaceID == spaceID && metadataRefreshGeneration == generation {
            bookmarksForActiveSpace = bookmarks
        }
    }

    private func persistStartFavorites(spaceID: UUID, slots: [FavoriteSlot]) {
        let storage = self.storage
        enqueuePersistenceWrite(
            category: .bookmarksAndFavorites,
            spaceID: spaceID,
            failureKey: "favorites:\(spaceID.uuidString)"
        ) {
            try await storage.saveStartFavorites(spaceID: spaceID, slots: slots)
        }
    }

    // MARK: - Session Persistence & Restoration (Normal Spaces Only)

    /// Produces a normal-browsing-only `SessionSnapshot`.
    /// Private tabs and transient auth-secret callback URLs are NEVER persisted (A06/A14/A45/A63).
    public func makeSessionSnapshot() -> SessionSnapshot {
        let normalSpaces = tabStore.spaces
        var savedTabs: [SavedTabRecord] = []
        var validNormalTabIDsBySpace: [UUID: Set<UUID>] = [:]

        for space in normalSpaces {
            let spaceTabs = tabStore.tabs(inSpace: space.id)
            var idSet = Set<UUID>()
            for (index, tab) in spaceTabs.enumerated() where !tab.isPrivate {
                idSet.insert(tab.id)
                let persistedURL: String?
                let persistedTitle: String
                if tab.isStartPage {
                    persistedURL = nil
                    persistedTitle = "Start Page"
                } else if let url = tab.url, PrivacyBoundary.isEligibleForPersistence(url: url) {
                    persistedURL = url.absoluteString
                    persistedTitle = PrivacyBoundary.sanitizedTitle(tab.title, fallbackURL: url)
                } else {
                    persistedURL = nil
                    persistedTitle = "Start Page"
                }
                savedTabs.append(
                    SavedTabRecord(
                        id: tab.id,
                        spaceID: space.id,
                        pinID: tab.isPinned ? tab.pinID : nil,
                        isPinned: tab.isPinned,
                        title: persistedTitle,
                        url: persistedURL,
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

        let cleanGlobalPins = tabStore.globalPins.filter { pin in
            PrivacyBoundary.isEligibleForSharedPin(url: URL(string: pin.url))
        }

        return SessionSnapshot(
            spaces: normalSpaces,
            globalPins: cleanGlobalPins,
            savedTabs: savedTabs,
            selectedTabBySpace: selectedNormalBySpace,
            activeSpaceID: tabStore.activeSpaceID
        )
    }

    public func persistSessionNow() async {
        pendingSessionSaveTask?.cancel()
        pendingSessionSaveTask = nil
        if storageAvailabilityState.isPersistent && sessionRestoreStatus.allowsSessionOverwrite {
            let snapshot = makeSessionSnapshot()
            let storage = self.storage
            enqueuePersistenceWrite(category: .sessionSnapshot, spaceID: nil, failureKey: "session") {
                try await storage.saveSessionSnapshot(snapshot)
            }
        }
        await flushPendingPersistenceWrites(saveSnapshotIfPending: false)
    }

    public func flushPendingPersistenceWrites() async {
        await flushPendingPersistenceWrites(saveSnapshotIfPending: true)
    }

    private func flushPendingPersistenceWrites(saveSnapshotIfPending: Bool) async {
        let hadDebouncedSave = (pendingSessionSaveTask != nil)
        pendingSessionSaveTask?.cancel()
        pendingSessionSaveTask = nil

        if saveSnapshotIfPending && hadDebouncedSave && storageAvailabilityState.isPersistent && sessionRestoreStatus.allowsSessionOverwrite {
            let snapshot = makeSessionSnapshot()
            let storage = self.storage
            enqueuePersistenceWrite(category: .sessionSnapshot, spaceID: nil, failureKey: "session") {
                try await storage.saveSessionSnapshot(snapshot)
            }
        }

        if let task = lastPersistenceTask {
            await task.value
        }
        await downloadManager.flushPendingPersistenceWrites()
        if lastPersistenceError == nil && storageAvailabilityState.isPersistent && sessionRestoreStatus.allowsSessionOverwrite {
            hasUnsavedNormalSessionChanges = false
        }
    }

    /// Restores the saved normal-browsing session with strict read-error distinction (A69) and
    /// merges any pre-restore / temporary-session user tabs & live Private tabs cleanly (A70).
    public func restoreSession() async {
        sessionRestoreStatus = .inProgress
        databaseRecoveryNotice = await storage.recoveryNotice
        let currentState = await storage.availabilityState
        storageAvailabilityState = currentState

        let snapshot: SessionSnapshot?
        do {
            snapshot = try await storage.loadSessionSnapshot()
        } catch is CancellationError {
            sessionRestoreStatus = .notStarted
            return
        } catch {
            // A69: Distinguish failed read from empty DB — NEVER overwrite unread saved session data!
            let kind = BrowserDatabase.classifyOpenFailure(error)
            sessionRestoreStatus = .failed(kind: kind, reason: error.localizedDescription)
            storageAvailabilityState = .degradedTemporary(
                kind: kind,
                reason: "Could not restore saved session: \(error.localizedDescription)",
                canRetry: true
            )
            hasCompletedInitialRestore = false
            return
        }

        guard let snapshot, !snapshot.spaces.isEmpty else {
            sessionRestoreStatus = .emptyInitial
            hasCompletedInitialRestore = true
            await refreshSpaceMetadata()
            return
        }

        // A70: Capture any live Private tabs and pre-restore / temporary user-touched normal tabs
        // so delayed startup restoration or storage retry NEVER discards user activity!
        let wasViewingPrivate = tabStore.activeTab.isPrivate
        let preRestoreActiveTabID = tabStore.activeTabID
        let preRestoreSpacesByID = Dictionary(uniqueKeysWithValues: tabStore.spaces.map { ($0.id, $0) })
        let preservedPrivateTabs = tabStore.tabs.filter(\.isPrivate)
        let preservedNormalTabs = tabStore.tabs.filter { tab in
            guard !tab.isPrivate else { return false }
            return userTouchedTabIDsBeforeRestore.contains(tab.id) || (!tab.isStartPage && tab.url != nil)
        }
        let preservedTabIDs = Set(preservedPrivateTabs.map(\.id) + preservedNormalTabs.map(\.id))

        // Tear down ONLY unpreserved initial placeholder tabs; keep live user & private WebViews intact.
        for existingTab in tabStore.tabs where !preservedTabIDs.contains(existingTab.id) {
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

        let userKeptPreRestoreFocus = wasViewingPrivate
            || (userPerformedPreRestoreActivity && (preservedTabIDs.contains(preRestoreActiveTabID) || userSelectedSpaceBeforeRestore != nil))

        var restoredTabs: [BrowserTab] = []
        restoredTabs.reserveCapacity(sortedSaved.count + preservedNormalTabs.count + preservedPrivateTabs.count)
        let preservedNormalIDs = Set(preservedNormalTabs.map(\.id))

        for saved in sortedSaved where !preservedNormalIDs.contains(saved.id) {
            var validatedURL: URL?
            if let rawURL = saved.url, !rawURL.isEmpty {
                if case .navigate(let safeURL) = urlResolver.resolve(rawURL, searchConfig: settings.searchProvider),
                   PrivacyBoundary.isEligibleForPersistence(url: safeURL)
                {
                    validatedURL = safeURL
                }
            }

            let isForeground = !userKeptPreRestoreFocus && (saved.id == foregroundTabID)
            let shouldLazyLoad = (validatedURL != nil) && !isForeground
            let tab = BrowserTab(
                id: saved.id,
                identity: .space(saved.spaceID),
                pinID: saved.pinID,
                isPinned: saved.isPinned,
                isStartPage: validatedURL == nil,
                title: saved.title,
                url: validatedURL,
                isPendingLazyLoad: shouldLazyLoad,
                lastActiveAt: saved.lastActiveAt
            )
            restoredTabs.append(tab)
        }

        // Map preserved pre-restore normal tabs into valid restored Spaces.
        let restoredSpaceIDs = Set(snapshot.spaces.map(\.id))
        var mappedPreservedActiveID = preRestoreActiveTabID
        var mappedPreservedNormalTabs: [BrowserTab] = []
        for tab in preservedNormalTabs {
            let sourceSpaceID = tab.identity.spaceID
            let targetSpaceID: UUID
            if let sourceSpaceID, restoredSpaceIDs.contains(sourceSpaceID) {
                targetSpaceID = sourceSpaceID
            } else if let sourceSpaceID,
                      let oldName = preRestoreSpacesByID[sourceSpaceID]?.name,
                      let matchedByName = snapshot.spaces.first(where: { $0.name == oldName })
            {
                targetSpaceID = matchedByName.id
            } else {
                targetSpaceID = resolvedActiveSpaceID
            }

            if tab.identity == .space(targetSpaceID) {
                mappedPreservedNormalTabs.append(tab)
            } else {
                // Live WebView cannot cross identities; recreate tab entry cleanly in the target Space.
                teardownTabResources(for: tab.id)
                let migrated = BrowserTab(
                    id: UUID(),
                    identity: .space(targetSpaceID),
                    pinID: nil,
                    isPinned: tab.isPinned,
                    isStartPage: tab.isStartPage,
                    title: tab.title,
                    url: tab.url,
                    isPendingLazyLoad: !tab.isStartPage && tab.url != nil,
                    lastActiveAt: tab.lastActiveAt
                )
                if tab.id == preRestoreActiveTabID {
                    mappedPreservedActiveID = migrated.id
                }
                mappedPreservedNormalTabs.append(migrated)
            }
        }

        let targetInitialActiveSpaceID: UUID
        if let userSpace = userSelectedSpaceBeforeRestore, restoredSpaceIDs.contains(userSpace) {
            targetInitialActiveSpaceID = userSpace
        } else if let userSpace = userSelectedSpaceBeforeRestore,
                  let oldName = preRestoreSpacesByID[userSpace]?.name,
                  let matched = snapshot.spaces.first(where: { $0.name == oldName })
        {
            targetInitialActiveSpaceID = matched.id
        } else {
            targetInitialActiveSpaceID = resolvedActiveSpaceID
        }

        let restoredStore = TabStore(
            spaces: snapshot.spaces,
            initialTabs: restoredTabs + mappedPreservedNormalTabs + preservedPrivateTabs,
            activeSpaceID: targetInitialActiveSpaceID,
            globalPins: snapshot.globalPins
        )
        restoredStore.syncGlobalPinsAcrossNormalSpaces()

        for (spaceID, selectedID) in snapshot.selectedTabBySpace {
            if restoredStore.tab(withID: selectedID)?.identity == .space(spaceID) {
                restoredStore.selectTab(id: selectedID)
            }
        }

        if wasViewingPrivate && restoredStore.tab(withID: preRestoreActiveTabID) != nil {
            restoredStore.selectTab(id: preRestoreActiveTabID)
        } else if userPerformedPreRestoreActivity && restoredStore.tab(withID: mappedPreservedActiveID) != nil {
            restoredStore.selectTab(id: mappedPreservedActiveID)
        } else {
            restoredStore.selectSpace(id: targetInitialActiveSpaceID)
        }

        self.tabStore = restoredStore
        self.sessionRestoreStatus = .restored
        self.hasCompletedInitialRestore = true

        var updatedFavorites: [UUID: [FavoriteSlot]] = [:]
        for space in restoredStore.spaces {
            updatedFavorites[space.id] = favoritesBySpace[space.id] ?? FavoriteSlot.emptySlots(for: space.id)
        }
        self.favoritesBySpace = updatedFavorites

        let hadPreservedNormalActivity = !mappedPreservedNormalTabs.isEmpty
        userTouchedTabIDsBeforeRestore.removeAll()
        userSelectedSpaceBeforeRestore = nil
        userPerformedPreRestoreActivity = false
        if hadPreservedNormalActivity {
            hasUnsavedNormalSessionChanges = true
        }

        // Load ONLY the foreground active tab if it has a non-nil URL and no live WebView yet.
        let foregroundTab = self.activeTab
        if !foregroundTab.isStartPage,
           let url = foregroundTab.url,
           registry.existingWebView(for: foregroundTab.id) == nil
        {
            tabStore.updateTab(id: foregroundTab.id) { $0.isPendingLazyLoad = false }
            loadValidatedURL(url, in: foregroundTab.id)
        }

        await refreshSpaceMetadata()
    }

    // MARK: - Destructive Browsing Data Clearing (A04 / A05 / A65 / A66 / A68 / A71 / A72)

    @discardableResult
    public func clearCurrentSpaceData(
        spaceID: UUID? = nil,
        clearHistory: Bool = true,
        clearSiteData: Bool = true,
        clearDownloads: Bool = true
    ) async -> DataClearingResult {
        await clearCurrentSpaceData(
            spaceID: spaceID,
            scope: DataClearingScope(
                clearHistory: clearHistory,
                clearSiteData: clearSiteData,
                clearDownloads: clearDownloads,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
    }

    @discardableResult
    public func clearCurrentSpaceData(
        spaceID: UUID? = nil,
        scope: DataClearingScope
    ) async -> DataClearingResult {
        // A71: Capture confirmed target Space synchronously BEFORE the first `await`.
        let targetSpaceID = spaceID ?? activeSpaceID

        guard !scope.isEmpty else {
            return DataClearingResult(
                outcome: .completeSuccess,
                clearedCategories: [],
                failedCategories: [],
                errorMessages: []
            )
        }

        // A68: Invalidate ONLY the exact (category, targetSpaceID) write generations being cleared
        // so unrelated queued writes (other Spaces or unselected categories) drain and commit cleanly.
        var categoriesToInvalidate: [PersistenceWriteCategory] = []
        if scope.clearHistory { categoriesToInvalidate.append(.history) }
        if scope.clearBookmarksAndFavorites { categoriesToInvalidate.append(.bookmarksAndFavorites) }
        if scope.clearSavedTabsAndPins { categoriesToInvalidate.append(.sessionSnapshot) }
        invalidateWrites(categories: categoriesToInvalidate, spaceID: targetSpaceID)

        if scope.clearSavedTabsAndPins || scope.clearSiteData {
            pendingSessionSaveTask?.cancel()
            pendingSessionSaveTask = nil
        }
        if let inFlight = lastPersistenceTask {
            await inFlight.value
        }
        await downloadManager.flushPendingPersistenceWrites()

        var clearedCategories: [String] = []
        var failedCategories: [String] = []
        var errorMessages: [String] = []

        if scope.clearDownloads {
            downloadManager.clearNormalDownloadRecords(for: targetSpaceID)
        }

        // A65, A66, A78, A82: Distinguish closing tabs (`clearSavedTabsAndPins`) vs unloading live WebViews
        // while preserving saved tabs, UUIDs, pins, order, selection, globalPins, and other Spaces' closed tabs.
        if scope.clearSavedTabsAndPins {
            let currentActiveSpace = tabStore.activeSpaceID
            let currentActiveTab = tabStore.activeTabID
            let wasActiveInTargetSpace = (tabStore.activeTab.identity == .space(targetSpaceID))

            for tab in tabStore.tabs(inSpace: targetSpaceID) {
                teardownTabResources(for: tab.id)
            }
            let remainingOtherTabs = tabStore.tabs.filter { $0.identity != .space(targetSpaceID) }
            let freshStart = BrowserTab(identity: .space(targetSpaceID))
            // A78/A82: Drop only targetSpaceID's closed tabs while preserving every other Space's undo stack.
            var preservedClosedTabs = tabStore.closedTabsBySpace
            preservedClosedTabs.removeValue(forKey: targetSpaceID)
            // A66: Current-Space clearing NEVER deletes globalPins shared with other Spaces!
            let rebuiltStore = TabStore(
                spaces: tabStore.spaces,
                initialTabs: remainingOtherTabs + [freshStart],
                activeSpaceID: currentActiveSpace,
                globalPins: tabStore.globalPins,
                closedTabsBySpace: preservedClosedTabs
            )
            for (otherSpaceID, tabID) in tabStore.selectedTabBySpace where otherSpaceID != targetSpaceID {
                if rebuiltStore.tab(withID: tabID)?.identity == .space(otherSpaceID) {
                    rebuiltStore.selectTab(id: tabID)
                }
            }
            if wasActiveInTargetSpace {
                rebuiltStore.selectTab(id: freshStart.id)
            } else if rebuiltStore.tab(withID: currentActiveTab) != nil {
                rebuiltStore.selectTab(id: currentActiveTab)
            } else {
                rebuiltStore.selectSpace(id: currentActiveSpace)
            }
            self.tabStore = rebuiltStore
        } else {
            if scope.unloadsLiveWebViewsWhilePreservingTabs {
                unloadLiveWebViewsPreservingTabs(inSpaceIDs: [targetSpaceID])
            }
            if scope.clearHistory {
                tabStore.clearClosedTabs(inSpace: targetSpaceID)
            }
        }

        let dbCategories: [String] = [
            scope.clearHistory ? "browsing history" : nil,
            scope.clearDownloads ? "download records" : nil,
            scope.clearBookmarksAndFavorites ? "bookmarks and Start Page favorites" : nil,
            scope.clearSavedTabsAndPins ? "open/saved tabs and local pins" : nil,
        ].compactMap { $0 }

        if !dbCategories.isEmpty {
            do {
                try await storage.clearSpaceData(spaceID: targetSpaceID, scope: scope)
                clearedCategories.append(contentsOf: dbCategories)
            } catch {
                failedCategories.append(contentsOf: dbCategories)
                errorMessages.append(error.localizedDescription)
            }
        }

        if scope.clearHistory {
            historyCacheBySpace[targetSpaceID] = []
            if activeSpaceID == targetSpaceID {
                recentHistoryForActiveSpace = []
            }
        }
        if scope.clearBookmarksAndFavorites {
            bookmarksCacheBySpace[targetSpaceID] = []
            favoritesBySpace[targetSpaceID] = FavoriteSlot.emptySlots(for: targetSpaceID)
            if activeSpaceID == targetSpaceID {
                bookmarksForActiveSpace = []
            }
        }
        if scope.clearSiteData {
            await registry.clearWebsiteData(for: .space(targetSpaceID))
            clearedCategories.append("cookies and cached site data")
        }

        // A72: Surface post-clear session snapshot & metadata refresh errors honestly!
        if storageAvailabilityState.isPersistent
            && sessionRestoreStatus.allowsSessionOverwrite
            && (scope.clearSavedTabsAndPins || scope.clearSiteData)
        {
            do {
                try await storage.saveSessionSnapshot(makeSessionSnapshot())
            } catch {
                failedCategories.append("session snapshot update")
                errorMessages.append(error.localizedDescription)
            }
        }

        do {
            try await refreshSpaceMetadataStrict(for: targetSpaceID)
        } catch {
            failedCategories.append("metadata refresh")
            errorMessages.append(error.localizedDescription)
        }

        return makeClearingResult(
            clearedCategories: clearedCategories,
            failedCategories: failedCategories,
            errorMessages: errorMessages
        )
    }

    @discardableResult
    public func clearAllBrowsingData() async -> DataClearingResult {
        await clearAllBrowsingData(
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: true,
                clearDownloads: true,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
    }

    @discardableResult
    public func clearAllBrowsingData(scope: DataClearingScope) async -> DataClearingResult {
        guard !scope.isEmpty else {
            return DataClearingResult(
                outcome: .completeSuccess,
                clearedCategories: [],
                failedCategories: [],
                errorMessages: []
            )
        }

        // A68: Bump ONLY the global generation counters for selected categories.
        var categoriesToInvalidate: [PersistenceWriteCategory] = []
        if scope.clearHistory { categoriesToInvalidate.append(.history) }
        if scope.clearBookmarksAndFavorites { categoriesToInvalidate.append(.bookmarksAndFavorites) }
        if scope.clearSavedTabsAndPins { categoriesToInvalidate.append(.sessionSnapshot) }
        invalidateWrites(categories: categoriesToInvalidate, spaceID: nil)

        if scope.clearSavedTabsAndPins || scope.clearSiteData {
            pendingSessionSaveTask?.cancel()
            pendingSessionSaveTask = nil
        }
        if let inFlight = lastPersistenceTask {
            await inFlight.value
        }
        await downloadManager.flushPendingPersistenceWrites()

        let currentSpaces = tabStore.spaces
        let currentActiveSpace = tabStore.activeSpaceID
        let allNormalSpaceIDs = Set(currentSpaces.map(\.id))
        var clearedCategories: [String] = []
        var failedCategories: [String] = []
        var errorMessages: [String] = []

        if scope.clearDownloads {
            downloadManager.clearNormalDownloadRecords(for: nil)
        }

        if scope.clearSavedTabsAndPins {
            let privateTabs = tabStore.tabs.filter(\.isPrivate)
            let wasViewingPrivate = tabStore.activeTab.isPrivate
            let previousActiveTab = tabStore.activeTabID

            for tab in tabStore.tabs where !tab.isPrivate {
                teardownTabResources(for: tab.id)
            }
            let freshStart = BrowserTab(identity: .space(currentActiveSpace))
            let rebuiltStore = TabStore(
                spaces: currentSpaces,
                initialTabs: [freshStart] + privateTabs,
                activeSpaceID: currentActiveSpace,
                globalPins: [],
                closedTabsBySpace: [:]
            )
            if wasViewingPrivate, rebuiltStore.tab(withID: previousActiveTab) != nil {
                rebuiltStore.selectTab(id: previousActiveTab)
            }
            self.tabStore = rebuiltStore
        } else {
            if scope.unloadsLiveWebViewsWhilePreservingTabs {
                unloadLiveWebViewsPreservingTabs(inSpaceIDs: allNormalSpaceIDs)
            }
            if scope.clearHistory {
                tabStore.clearClosedTabs(inSpace: nil)
            }
        }

        let dbCategories: [String] = [
            scope.clearHistory ? "browsing history" : nil,
            scope.clearDownloads ? "download records" : nil,
            scope.clearBookmarksAndFavorites ? "bookmarks and Start Page favorites" : nil,
            scope.clearSavedTabsAndPins ? "open/saved tabs, local pins, and shared cross-Space pins" : nil,
        ].compactMap { $0 }

        if !dbCategories.isEmpty {
            do {
                try await storage.clearAllNormalData(scope: scope)
                clearedCategories.append(contentsOf: dbCategories)
            } catch {
                failedCategories.append(contentsOf: dbCategories)
                errorMessages.append(error.localizedDescription)
            }
        }

        if scope.clearHistory {
            historyCacheBySpace.removeAll()
            recentHistoryForActiveSpace = []
        }
        if scope.clearBookmarksAndFavorites {
            bookmarksCacheBySpace.removeAll()
            bookmarksForActiveSpace = []
            var resetFavorites: [UUID: [FavoriteSlot]] = [:]
            for space in currentSpaces {
                resetFavorites[space.id] = FavoriteSlot.emptySlots(for: space.id)
            }
            favoritesBySpace = resetFavorites
        }
        if scope.clearSiteData {
            for space in currentSpaces {
                await registry.clearWebsiteData(for: .space(space.id))
            }
            clearedCategories.append("cookies and cached site data")
        }

        // A72: Surface post-clear snapshot & metadata refresh errors honestly!
        if storageAvailabilityState.isPersistent
            && sessionRestoreStatus.allowsSessionOverwrite
            && (scope.clearSavedTabsAndPins || scope.clearSiteData)
        {
            do {
                try await storage.saveSessionSnapshot(makeSessionSnapshot())
            } catch {
                failedCategories.append("session snapshot update")
                errorMessages.append(error.localizedDescription)
            }
        }

        do {
            try await refreshSpaceMetadataStrict(for: activeSpaceID)
        } catch {
            failedCategories.append("metadata refresh")
            errorMessages.append(error.localizedDescription)
        }

        return makeClearingResult(
            clearedCategories: clearedCategories,
            failedCategories: failedCategories,
            errorMessages: errorMessages
        )
    }

    /// A65: Tears down all live `WKWebView` instances in the specified normal Spaces while
    /// preserving every genuine Start Page and eligible non-StartPage tab's exact UUID, URL,
    /// pins, order, selection, and `globalPins`.
    /// Retained eligible non-StartPage tabs are marked `isPendingLazyLoad = true` (no immediate reload);
    /// transient unsafe/auth-secret or blank-popup tabs are dropped cleanly (spawning a single Start
    /// Page only if that Space would otherwise become empty) so secrets never persist or linger in undo stacks.
    private func unloadLiveWebViewsPreservingTabs(inSpaceIDs spaceIDs: Set<UUID>) {
        var unsafeTabIDs = Set<UUID>()
        var spacesWithTabsBefore = Set<UUID>()

        for tab in tabStore.tabs {
            guard case .space(let sid) = tab.identity, spaceIDs.contains(sid) else {
                continue
            }
            spacesWithTabsBefore.insert(sid)
            teardownTabResources(for: tab.id)
            guard !tab.isStartPage else { continue }

            if let url = tab.url, PrivacyBoundary.isEligibleForPersistence(url: url) {
                let cleanTitle = PrivacyBoundary.sanitizedTitle(tab.title, fallbackURL: url)
                tabStore.updateTab(id: tab.id) { current in
                    current.title = cleanTitle
                    current.isPendingLazyLoad = true
                    current.isLoading = false
                    current.estimatedProgress = 0
                    current.canGoBack = false
                    current.canGoForward = false
                    current.lastError = nil
                    current.isWebContentTerminated = false
                }
            } else {
                unsafeTabIDs.insert(tab.id)
            }
        }

        guard !unsafeTabIDs.isEmpty else {
            return
        }

        let previousActiveSpaceID = tabStore.activeSpaceID
        let previousActiveTabID = tabStore.activeTabID
        let previousSelectedBySpace = tabStore.selectedTabBySpace
        var retainedTabs = tabStore.tabs.filter { !unsafeTabIDs.contains($0.id) }

        // Spawn a single clean Start Page ONLY for an affected Space that lost its last tab.
        for sid in spacesWithTabsBefore {
            if !retainedTabs.contains(where: { $0.identity == .space(sid) }) {
                retainedTabs.append(BrowserTab(identity: .space(sid)))
            }
        }

        let rebuiltStore = TabStore(
            spaces: tabStore.spaces,
            initialTabs: retainedTabs,
            activeSpaceID: previousActiveSpaceID,
            globalPins: tabStore.globalPins,
            closedTabsBySpace: tabStore.closedTabsBySpace
        )
        for (sid, selectedID) in previousSelectedBySpace {
            if rebuiltStore.tab(withID: selectedID)?.identity == .space(sid) {
                rebuiltStore.selectTab(id: selectedID)
            }
        }
        if rebuiltStore.tab(withID: previousActiveTabID) != nil {
            rebuiltStore.selectTab(id: previousActiveTabID)
        } else {
            rebuiltStore.selectSpace(id: previousActiveSpaceID)
        }
        self.tabStore = rebuiltStore
    }

    private func makeClearingResult(
        clearedCategories: [String],
        failedCategories: [String],
        errorMessages: [String]
    ) -> DataClearingResult {
        let outcome: DataClearingOutcome
        if failedCategories.isEmpty {
            outcome = .completeSuccess
        } else if clearedCategories.isEmpty {
            outcome = .failed
        } else {
            outcome = .partialSuccess
        }
        return DataClearingResult(
            outcome: outcome,
            clearedCategories: clearedCategories,
            failedCategories: failedCategories,
            errorMessages: errorMessages
        )
    }

    private func captureWriteToken(
        category: PersistenceWriteCategory,
        spaceID: UUID?
    ) -> ScopedWriteToken {
        let globalGen = globalWriteGenByCategory[category] ?? 0
        let spaceGen = spaceID.flatMap { spaceWriteGenByCategory[category]?[$0] } ?? 0
        return ScopedWriteToken(
            category: category,
            spaceID: spaceID,
            globalGeneration: globalGen,
            spaceGeneration: spaceGen
        )
    }

    private func isWriteTokenCurrent(_ token: ScopedWriteToken) -> Bool {
        guard (globalWriteGenByCategory[token.category] ?? 0) == token.globalGeneration else {
            return false
        }
        if let spaceID = token.spaceID {
            return (spaceWriteGenByCategory[token.category]?[spaceID] ?? 0) == token.spaceGeneration
        }
        return true
    }

    private func invalidateWrites(categories: [PersistenceWriteCategory], spaceID: UUID?) {
        for category in categories {
            if let spaceID {
                spaceWriteGenByCategory[category, default: [:]][spaceID, default: 0] &+= 1
            } else {
                globalWriteGenByCategory[category, default: 0] &+= 1
            }
        }
        // A80: Prune any unresolved persistence failures whose scoped generation was invalidated
        // so explicitly cleared data is NEVER resurrected on later retry or termination.
        unresolvedPersistenceFailures = unresolvedPersistenceFailures.filter {
            isWriteTokenCurrent($0.value.token)
        }
    }

    private func enqueuePersistenceWrite(
        category: PersistenceWriteCategory,
        spaceID: UUID?,
        failureKey: String? = nil,
        token: ScopedWriteToken? = nil,
        operation: @escaping @Sendable () async throws -> Void
    ) {
        let expectedToken = token ?? captureWriteToken(category: category, spaceID: spaceID)
        pendingPersistenceCount += 1
        let previous = lastPersistenceTask
        let next = Task { @MainActor [weak self] in
            defer {
                if let self {
                    self.pendingPersistenceCount = max(0, self.pendingPersistenceCount - 1)
                }
            }
            if let previous {
                await previous.value
            }
            guard let self, !Task.isCancelled, self.isWriteTokenCurrent(expectedToken) else {
                return
            }
            do {
                try await operation()
                if let failureKey {
                    self.unresolvedPersistenceFailures.removeValue(forKey: failureKey)
                }
            } catch is CancellationError {
                return
            } catch let storageError as StorageRuntimeError {
                if case .rejectedByPrivacyPolicy = storageError {
                    return
                }
                let message = storageError.localizedDescription
                self.lastPersistenceError = message
                self.hasUnsavedNormalSessionChanges = true
                if let failureKey {
                    self.unresolvedPersistenceFailures[failureKey] = UnresolvedPersistenceEntry(
                        key: failureKey,
                        token: expectedToken,
                        reason: message,
                        retryOperation: operation
                    )
                }
                if self.isCapturingFlushErrors {
                    self.flushCapturedErrors.append(message)
                }
            } catch {
                let message = error.localizedDescription
                self.lastPersistenceError = message
                self.hasUnsavedNormalSessionChanges = true
                if let failureKey {
                    self.unresolvedPersistenceFailures[failureKey] = UnresolvedPersistenceEntry(
                        key: failureKey,
                        token: expectedToken,
                        reason: message,
                        retryOperation: operation
                    )
                }
                if self.isCapturingFlushErrors {
                    self.flushCapturedErrors.append(message)
                }
            }
        }
        lastPersistenceTask = next
    }

    private func recordPreRestoreUserActivity(tabID: UUID? = nil, spaceID: UUID? = nil) {
        let shouldTrack = (!hasCompletedInitialRestore && !sessionRestoreStatus.allowsSessionOverwrite)
            || !storageAvailabilityState.isPersistent
        guard shouldTrack else { return }
        userPerformedPreRestoreActivity = true
        if let tabID {
            userTouchedTabIDsBeforeRestore.insert(tabID)
        }
        if let spaceID {
            userSelectedSpaceBeforeRestore = spaceID
        }
    }

    private func notifyNormalSessionChanged() {
        hasUnsavedNormalSessionChanges = true
        onSessionChanged?()
        guard !runtime.isRunningTests,
              storageAvailabilityState.isPersistent,
              sessionRestoreStatus.allowsSessionOverwrite
        else {
            return
        }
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
        if updated.searchProvider.engine == .custom {
            let template = updated.searchProvider.customTemplate ?? ""
            guard urlResolver.validateCustomSearchTemplate(template) else {
                lastRejectionNotice = .invalidCustomSearchTemplate
                return
            }
        }
        settings = updated
        onSettingsChanged?(updated)
    }

    @discardableResult
    public func setSearchProvider(_ provider: SearchProviderConfig) -> Bool {
        if provider.engine == .custom {
            guard urlResolver.validateCustomSearchTemplate(provider.customTemplate ?? "") else {
                lastRejectionNotice = .invalidCustomSearchTemplate
                return false
            }
        }
        lastRejectionNotice = nil
        updateSettings { $0.searchProvider = provider }
        return true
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
            if !tab.isPrivate {
                notifyNormalSessionChanged()
            }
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
                current.isStartPage = false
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
            if !tab.isPrivate {
                notifyNormalSessionChanged()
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

        // A81: Explicit reload on a lazy-unloaded active tab materializes its WebView and loads cleanly.
        if tab.isPendingLazyLoad && registry.existingWebView(for: tab.id) == nil, let url = tab.url {
            tabStore.updateTab(id: tab.id) { $0.isPendingLazyLoad = false }
            loadValidatedURL(url, in: tab.id)
            return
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

        // A81: Explicit hard reload on a lazy-unloaded active tab materializes its WebView and loads cleanly.
        if tab.isPendingLazyLoad && registry.existingWebView(for: tab.id) == nil, let url = tab.url {
            tabStore.updateTab(id: tab.id) { $0.isPendingLazyLoad = false }
            loadValidatedURL(url, in: tab.id)
            return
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
        let targetIdentity = identity ?? activeTab.identity
        if activate {
            resetTransientTabState(dismissFindBar: true)
        }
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

        recordPreRestoreUserActivity(tabID: created.id)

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
        let targetSessionID = sessionID ?? tabStore.activePrivateSessionID ?? UUID()
        return openNewTab(in: .privateSession(targetSessionID), url: url, activate: true)
    }

    @discardableResult
    public func switchToActivePrivateSession() -> BrowserTab? {
        guard tabStore.hasActivePrivateSession else { return nil }
        resetTransientTabState(dismissFindBar: true)
        let selected = tabStore.switchToActivePrivateSession()
        ensureActiveTabLoadedIfPending()
        return selected
    }

    public func closeActivePrivateSession() {
        guard let sessionID = tabStore.activePrivateSessionID else { return }
        resetTransientTabState(dismissFindBar: true)
        downloadManager.clearPrivateDownloads(for: sessionID)
        let removed = tabStore.closePrivateSession(sessionID: sessionID)
        for tab in removed {
            teardownTabResources(for: tab.id)
        }
        Task { @MainActor [weak self] in
            await self?.registry.destroyPrivateSession(sessionID)
        }
        ensureActiveTabLoadedIfPending()
    }

    public func closeTab(id: UUID? = nil) {
        let targetID = id ?? activeTabID
        if targetID == activeTabID {
            resetTransientTabState(dismissFindBar: true)
        }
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
        guard !activeTab.isPrivate else { return nil }
        resetTransientTabState(dismissFindBar: true)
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
        resetTransientTabState(dismissFindBar: true)
        guard let duplicated = tabStore.duplicateTab(id: targetID) else {
            return nil
        }
        recordPreRestoreUserActivity(tabID: duplicated.id)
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
        recordPreRestoreUserActivity(tabID: updated.id)
        if !updated.isPrivate {
            notifyNormalSessionChanged()
        }
    }

    public func canSharePinAcrossSpaces(tabID: UUID? = nil) -> Bool {
        let targetID = tabID ?? activeTabID
        guard let tab = tabStore.tab(withID: targetID),
              !tab.isPrivate,
              !tab.isStartPage,
              !tab.isSharedPin,
              let url = tab.url
        else {
            return false
        }
        return PrivacyBoundary.isEligibleForSharedPin(url: url)
    }

    public func requestSharePinAcrossSpaces(tabID: UUID) {
        guard let tab = tabStore.tab(withID: tabID),
              !tab.isPrivate,
              !tab.isStartPage,
              let url = tab.url
        else {
            return
        }
        guard PrivacyBoundary.isEligibleForSharedPin(url: url) else {
            lastRejectionNotice = .authSecretNotPersistable
            return
        }
        pendingSharePinConfirmationTabID = tabID
    }

    public func confirmPendingSharePinAcrossSpaces() {
        guard let tabID = pendingSharePinConfirmationTabID else { return }
        pendingSharePinConfirmationTabID = nil
        sharePinAcrossSpaces(tabID: tabID)
    }

    public func cancelPendingSharePinAcrossSpaces() {
        pendingSharePinConfirmationTabID = nil
    }

    public func sharePinAcrossSpaces(tabID: UUID) {
        guard let tab = tabStore.tab(withID: tabID) else { return }
        guard !tab.isPrivate, !tab.isStartPage, PrivacyBoundary.isEligibleForSharedPin(url: tab.url) else {
            if let url = tab.url, !PrivacyBoundary.isEligibleForSharedPin(url: url) {
                lastRejectionNotice = .authSecretNotPersistable
            }
            return
        }
        guard tabStore.shareTabPinAcrossSpaces(tabID: tabID) != nil else { return }
        notifyNormalSessionChanged()
    }

    public func unshareGlobalPin(pinID: UUID) {
        tabStore.unshareGlobalPin(pinID: pinID)
        notifyNormalSessionChanged()
    }

    public func reorderTabs(sourceID: UUID, targetID: UUID) {
        guard tabStore.reorderTab(sourceID: sourceID, targetID: targetID) else { return }
        if !activeTab.isPrivate {
            notifyNormalSessionChanged()
        }
    }

    public func selectTab(id: UUID) {
        let previousActive = activeTabID
        guard tabStore.selectTab(id: id) != nil else { return }
        if previousActive != id {
            resetTransientTabState(dismissFindBar: true)
        }
        ensureActiveTabLoadedIfPending()
        if !activeTab.isPrivate {
            notifyNormalSessionChanged()
        }
    }

    public func selectTabAtNumberKey(_ number: Int) {
        let previousActive = activeTabID
        guard tabStore.selectTabAtNumberKey(number) != nil else { return }
        if previousActive != activeTabID {
            resetTransientTabState(dismissFindBar: true)
        }
        ensureActiveTabLoadedIfPending()
        if !activeTab.isPrivate {
            notifyNormalSessionChanged()
        }
    }

    public func selectNextTab() {
        let previousActive = activeTabID
        guard tabStore.selectNextTab() != nil else { return }
        if previousActive != activeTabID {
            resetTransientTabState(dismissFindBar: true)
        }
        ensureActiveTabLoadedIfPending()
        if !activeTab.isPrivate {
            notifyNormalSessionChanged()
        }
    }

    public func selectPreviousTab() {
        let previousActive = activeTabID
        guard tabStore.selectPreviousTab() != nil else { return }
        if previousActive != activeTabID {
            resetTransientTabState(dismissFindBar: true)
        }
        ensureActiveTabLoadedIfPending()
        if !activeTab.isPrivate {
            notifyNormalSessionChanged()
        }
    }

    public func selectSpace(id spaceID: UUID) {
        let previousSpace = activeSpaceID
        let previousActive = activeTabID
        guard tabStore.selectSpace(id: spaceID) != nil else { return }
        recordPreRestoreUserActivity(spaceID: spaceID)
        if previousSpace != spaceID || previousActive != activeTabID {
            resetTransientTabState(dismissFindBar: true)
        }
        // A18: Immediately clear/swap active Space metadata to prevent stale cross-Space display.
        metadataRefreshGeneration &+= 1
        bookmarksForActiveSpace = bookmarksCacheBySpace[spaceID] ?? []
        recentHistoryForActiveSpace = historyCacheBySpace[spaceID] ?? []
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
        let trimmedAbs = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if isMainFrame {
            // Allow blank initial documents (`about:blank` or empty NSURL emitted by WebKit for `window.open("", ...)`).
            if trimmedAbs.isEmpty || trimmedAbs == "about:blank" {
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

        // Subframes may legitimately use `http`, `https`, blank initial documents, `about:srcdoc`, or `blob`.
        if lowerScheme == "http" || lowerScheme == "https" {
            return hasEmbeddedCredentials(url) ? .cancel : .allow
        }
        if trimmedAbs.isEmpty || trimmedAbs == "about:blank" || trimmedAbs == "about:srcdoc" || lowerScheme == "blob" {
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
            tab.isStartPage = true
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
        recordPreRestoreUserActivity(tabID: tabID)

        tabStore.updateTab(id: tabID) { tab in
            tab.isStartPage = false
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
        lastRecordedHistoryURLByTab.removeValue(forKey: tabID)
        if pendingSharePinConfirmationTabID == tabID {
            pendingSharePinConfirmationTabID = nil
        }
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
        // Blank WebKit popups (`isStartPage == false, url == nil`) DO receive live updates here (A20/A42).
        guard !currentTab.isStartPage else { return }

        let previousURL = currentTab.url
        let previousTitle = currentTab.title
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

        guard let updatedTab = tabStore.tab(withID: tabID),
              !updatedTab.isPrivate,
              let currentURL = updatedTab.url
        else {
            return
        }

        // A57: Same-document SPA route changes (`history.pushState`) update URL without firing `didCommit`.
        if let previousURL,
           previousURL.absoluteString != currentURL.absoluteString,
           !webView.isLoading
        {
            lastCommittedURLByTab[tabID] = currentURL
            if lastRecordedHistoryURLByTab[tabID] != currentURL.absoluteString {
                recordNormalHistoryVisit(for: updatedTab, url: currentURL)
            }
            notifyNormalSessionChanged()
        } else if updatedTab.title != previousTitle,
                  lastRecordedHistoryURLByTab[tabID] == currentURL.absoluteString
        {
            // A11: Update settled title without double-incrementing visitCount.
            updateNormalHistoryTitle(for: updatedTab, url: currentURL)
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
        // A11: Update stored history title once the page's final <title> has settled WITHOUT
        // double-incrementing visitCount (visit was already counted in `handleDidCommitNavigation`).
        if let updatedTab = tabStore.tab(withID: tabID),
           !updatedTab.isPrivate,
           let url = updatedTab.url
        {
            if lastRecordedHistoryURLByTab[tabID] == url.absoluteString {
                updateNormalHistoryTitle(for: updatedTab, url: url)
            } else {
                recordNormalHistoryVisit(for: updatedTab, url: url)
            }
        }
    }

    private func recordNormalHistoryVisit(for tab: BrowserTab, url: URL) {
        guard !tab.isPrivate,
              let spaceID = tab.identity.spaceID,
              PrivacyBoundary.isEligibleForPersistence(url: url)
        else {
            return
        }
        let storage = self.storage
        let urlString = url.absoluteString
        let cleanTitle = PrivacyBoundary.sanitizedTitle(tab.title, fallbackURL: url)
        let visitedAt = Date()
        let historyToken = captureWriteToken(category: .history, spaceID: spaceID)
        let refreshGen = metadataRefreshGeneration
        lastRecordedHistoryURLByTab[tab.id] = urlString

        enqueuePersistenceWrite(
            category: .history,
            spaceID: spaceID,
            failureKey: "history:\(spaceID.uuidString):\(urlString)",
            token: historyToken
        ) { [weak self] in
            try await storage.recordHistoryVisit(
                spaceID: spaceID,
                url: urlString,
                title: cleanTitle,
                visitedAt: visitedAt
            )
            let recent = try await storage.listRecentHistory(spaceID: spaceID, limit: 100)
            await MainActor.run { [weak self] in
                guard let self, self.isWriteTokenCurrent(historyToken) else { return }
                self.historyCacheBySpace[spaceID] = recent
                if self.activeSpaceID == spaceID && self.metadataRefreshGeneration == refreshGen {
                    self.recentHistoryForActiveSpace = recent
                }
            }
        }
    }

    private func updateNormalHistoryTitle(for tab: BrowserTab, url: URL) {
        guard !tab.isPrivate,
              let spaceID = tab.identity.spaceID,
              PrivacyBoundary.isEligibleForPersistence(url: url)
        else {
            return
        }
        let storage = self.storage
        let urlString = url.absoluteString
        let cleanTitle = PrivacyBoundary.sanitizedTitle(tab.title, fallbackURL: url)
        let historyToken = captureWriteToken(category: .history, spaceID: spaceID)
        let refreshGen = metadataRefreshGeneration

        enqueuePersistenceWrite(
            category: .history,
            spaceID: spaceID,
            failureKey: "history:\(spaceID.uuidString):\(urlString)",
            token: historyToken
        ) { [weak self] in
            try await storage.updateHistoryTitle(
                spaceID: spaceID,
                url: urlString,
                title: cleanTitle
            )
            let recent = try await storage.listRecentHistory(spaceID: spaceID, limit: 100)
            await MainActor.run { [weak self] in
                guard let self, self.isWriteTokenCurrent(historyToken) else { return }
                self.historyCacheBySpace[spaceID] = recent
                if self.activeSpaceID == spaceID && self.metadataRefreshGeneration == refreshGen {
                    self.recentHistoryForActiveSpace = recent
                }
            }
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
        let sourceOrigin = PrivacyBoundary.sanitizedDownloadOrigin(from: webView.url ?? tab.url)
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
              let openerTabID = lookupTabID(for: openerWebView)
        else {
            return nil
        }

        return createPopupWebView(
            openerTabID: openerTabID,
            configuration: configuration,
            requestedURL: navigationAction.request.url
        )
    }

    internal func createPopupWebView(
        openerTabID: UUID,
        configuration: WKWebViewConfiguration,
        requestedURL: URL?
    ) -> WKWebView? {
        guard let openerTab = tabStore.tab(withID: openerTabID) else {
            return nil
        }

        // A20/A42: Validate destination URL when provided. macOS WebKit passes a non-nil empty URL
        // (`NSURL(string: "")`) or `about:blank` when JS calls `window.open("", ...)` before setting
        // `popup.location.href`; both must be permitted as live blank popups (`initialURL = nil`).
        var initialURL: URL?
        if let requestedURL {
            let trimmedAbs = requestedURL.absoluteString
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if trimmedAbs.isEmpty || trimmedAbs == "about:blank" {
                initialURL = nil
            } else if navigationPolicy(for: requestedURL, isMainFrame: true) == .allow {
                initialURL = requestedURL
            } else if hasEmbeddedCredentials(requestedURL) {
                lastRejectionNotice = .credentialsNotAllowed
                return nil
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

        // A20/A42: Preserve opener's exact `BrowsingIdentity`, `openerTabID`, AND WebKit's exact
        // supplied `configuration`, keeping `isStartPage = false` even for initially blank popups
        // (`window.open("", ...)`) so redirects, scripts, and `postMessage` work normally.
        resetTransientTabState(dismissFindBar: true)
        let popupTab = tabStore.openNewTab(
            in: openerTab.identity,
            url: initialURL,
            title: initialURL.map { urlResolver.displayDomain(for: $0) } ?? "New Window",
            activate: true,
            isStartPage: false,
            openerTabID: openerTab.id
        )
        let popupWebView = prepareWebView(for: popupTab, inheritedConfiguration: configuration)

        if !popupTab.isPrivate {
            notifyNormalSessionChanged()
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
