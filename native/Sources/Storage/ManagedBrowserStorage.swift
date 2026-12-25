import Foundation

/// Non-blocking, failure-aware storage facade conforming to `BrowserStorageManaging` (A03 & A30).
///
/// Guarantees:
/// - Synchronous `init(databaseURL:)` performs ZERO disk or SQLite I/O (safe to construct at app launch).
/// - `initializeStorageIfNeeded()` opens/recovers `BrowserDatabase` asynchronously off `@MainActor`
///   with single-flight deduplication across concurrent callers.
/// - Non-corruption open failures enter `.degradedTemporary(kind:reason:canRetry:)` without touching
///   the user's existing database, and all storage operations throw `StorageRuntimeError.unavailable`
///   rather than silently succeeding as a no-op.
/// - `retryStorageInitialization()` allows live recovery once transient locks or permission issues resolve.
public actor ManagedBrowserStorage: BrowserStorageManaging {
    public let databaseURL: URL

    private let busyTimeoutMs: Int
    private let closeHandler: @Sendable (BrowserDatabase) async throws -> Void
    private var database: BrowserDatabase?
    private var state: StorageAvailabilityState = .initializing
    private var lifecycleGeneration: UInt64 = 0
    private var inFlightInitialization: (generation: UInt64, task: Task<Result<BrowserDatabase, any Error>, Never>)?
    private var isClosed = false

    public init(databaseURL: URL, busyTimeoutMs: Int = 5_000) {
        self.databaseURL = databaseURL
        self.busyTimeoutMs = busyTimeoutMs
        self.closeHandler = { db in
            try await db.closeStorage()
        }
    }

    internal init(
        databaseURL: URL,
        busyTimeoutMs: Int = 5_000,
        closeHandler: @escaping @Sendable (BrowserDatabase) async throws -> Void
    ) {
        self.databaseURL = databaseURL
        self.busyTimeoutMs = busyTimeoutMs
        self.closeHandler = closeHandler
    }

    public var availabilityState: StorageAvailabilityState {
        state
    }

    public var recoveryNotice: DatabaseRecoveryNotice? {
        state.recoveryNotice
    }

    private func advanceGeneration() -> UInt64 {
        lifecycleGeneration &+= 1
        return lifecycleGeneration
    }

    // MARK: - Lifecycle & Retry (A03 / A30 / A67 / A84)

    public func initializeStorageIfNeeded() async -> StorageAvailabilityState {
        if isClosed {
            return state
        }

        switch state {
        case .ready, .recovered:
            if database != nil {
                return state
            }
        case .degradedTemporary:
            return state
        case .initializing:
            break
        }

        if let pending = inFlightInitialization {
            _ = await pending.task.value
            return state
        }

        let generation = lifecycleGeneration
        let targetURL = databaseURL
        let timeoutMs = busyTimeoutMs
        let openTask = Task.detached(priority: .utility) { () -> Result<BrowserDatabase, any Error> in
            do {
                let opened = try BrowserDatabase.openOrRecover(
                    at: targetURL,
                    busyTimeoutMs: timeoutMs
                )
                return .success(opened)
            } catch {
                return .failure(error)
            }
        }

        inFlightInitialization = (generation: generation, task: openTask)
        let result = await openTask.value
        if inFlightInitialization?.generation == generation {
            inFlightInitialization = nil
        }

        // A84: If close() or retryStorageInitialization() advanced lifecycleGeneration while
        // suspended, close this stale DB immediately and never overwrite newer generation state.
        guard !isClosed, lifecycleGeneration == generation else {
            if case .success(let openedDB) = result {
                try? await closeHandler(openedDB)
            }
            return state
        }

        switch result {
        case .success(let openedDB):
            self.database = openedDB
            if let notice = openedDB.recoveryNotice {
                self.state = .recovered(notice)
            } else {
                self.state = .ready
            }
        case .failure(let error):
            self.database = nil
            let failureKind = BrowserDatabase.classifyOpenFailure(error)
            self.state = .degradedTemporary(
                kind: failureKind,
                reason: error.localizedDescription,
                canRetry: true
            )
        }

        return state
    }

    /// Advances the lifecycle generation, cleans up any stale pool or in-flight task from prior
    /// generations (including after a failed or timed-out `close()`), and re-establishes a healthy pool.
    public func retryStorageInitialization() async -> StorageAvailabilityState {
        let retryGeneration = advanceGeneration()
        isClosed = false

        let priorPending = inFlightInitialization
        inFlightInitialization = nil
        if let priorPending {
            let result = await priorPending.task.value
            if case .success(let staleDB) = result {
                try? await closeHandler(staleDB)
            }
            guard lifecycleGeneration == retryGeneration, !isClosed else {
                return state
            }
        }

        if let existingDatabase = database {
            database = nil
            try? await closeHandler(existingDatabase)
            guard lifecycleGeneration == retryGeneration, !isClosed else {
                return state
            }
        }

        state = .initializing
        return await initializeStorageIfNeeded()
    }

    /// Idempotently closes any open database pool and awaits/closes any in-flight open task (A67/A70/A84).
    /// Propagates real close errors to the caller rather than silently swallowing them.
    public func close() async throws {
        let closeGeneration = advanceGeneration()
        isClosed = true

        let pending = inFlightInitialization
        inFlightInitialization = nil
        if let pending {
            let result = await pending.task.value
            if case .success(let openedDB) = result {
                do {
                    try await closeHandler(openedDB)
                } catch {
                    if lifecycleGeneration == closeGeneration, database == nil {
                        database = openedDB
                    }
                    throw error
                }
            }
        }

        if let existingDatabase = database {
            try await closeHandler(existingDatabase)
            if lifecycleGeneration == closeGeneration {
                database = nil
            }
        }
    }

    public func closeStorage() async throws {
        try await close()
    }

    // MARK: - BrowserStorageManaging Forwarding

    public func loadSessionSnapshot() async throws -> SessionSnapshot? {
        let db = try await requireDatabase()
        return try await db.loadSessionSnapshot()
    }

    public func saveSessionSnapshot(_ snapshot: SessionSnapshot) async throws {
        let db = try await requireDatabase()
        try await db.saveSessionSnapshot(snapshot)
    }

    public func recordHistoryVisit(
        spaceID: UUID,
        url: String,
        title: String,
        visitedAt: Date
    ) async throws {
        let db = try await requireDatabase()
        try await db.recordHistoryVisit(spaceID: spaceID, url: url, title: title, visitedAt: visitedAt)
    }

    public func updateHistoryTitle(spaceID: UUID, url: String, title: String) async throws {
        let db = try await requireDatabase()
        try await db.updateHistoryTitle(spaceID: spaceID, url: url, title: title)
    }

    public func listRecentHistory(spaceID: UUID, limit: Int) async throws -> [HistoryRecord] {
        let db = try await requireDatabase()
        return try await db.listRecentHistory(spaceID: spaceID, limit: limit)
    }

    public func searchHistory(spaceID: UUID, query: String, limit: Int) async throws -> [HistoryRecord] {
        let db = try await requireDatabase()
        return try await db.searchHistory(spaceID: spaceID, query: query, limit: limit)
    }

    public func upsertBookmark(_ bookmark: BookmarkRecord) async throws -> BookmarkRecord {
        let db = try await requireDatabase()
        return try await db.upsertBookmark(bookmark)
    }

    public func deleteBookmark(id: Int64, spaceID: UUID) async throws {
        let db = try await requireDatabase()
        try await db.deleteBookmark(id: id, spaceID: spaceID)
    }

    public func deleteBookmarkByURL(spaceID: UUID, url: String) async throws {
        let db = try await requireDatabase()
        try await db.deleteBookmarkByURL(spaceID: spaceID, url: url)
    }

    public func listBookmarks(spaceID: UUID) async throws -> [BookmarkRecord] {
        let db = try await requireDatabase()
        return try await db.listBookmarks(spaceID: spaceID)
    }

    public func listStartFavorites(spaceID: UUID) async throws -> [BookmarkRecord] {
        let db = try await requireDatabase()
        return try await db.listStartFavorites(spaceID: spaceID)
    }

    public func saveStartFavorites(spaceID: UUID, slots: [FavoriteSlot]) async throws {
        let db = try await requireDatabase()
        try await db.saveStartFavorites(spaceID: spaceID, slots: slots)
    }

    public func searchBookmarks(spaceID: UUID, query: String, limit: Int) async throws -> [BookmarkRecord] {
        let db = try await requireDatabase()
        return try await db.searchBookmarks(spaceID: spaceID, query: query, limit: limit)
    }

    public func upsertDownload(_ download: DownloadRecord) async throws {
        let db = try await requireDatabase()
        try await db.upsertDownload(download)
    }

    public func listDownloads(spaceID: UUID) async throws -> [DownloadRecord] {
        let db = try await requireDatabase()
        return try await db.listDownloads(spaceID: spaceID)
    }

    public func deleteDownload(id: UUID) async throws {
        let db = try await requireDatabase()
        try await db.deleteDownload(id: id)
    }

    public func clearSpaceData(spaceID: UUID, scope: DataClearingScope) async throws {
        let db = try await requireDatabase()
        try await db.clearSpaceData(spaceID: spaceID, scope: scope)
    }

    public func clearAllNormalData(scope: DataClearingScope) async throws {
        let db = try await requireDatabase()
        try await db.clearAllNormalData(scope: scope)
    }

    public func upsertSiteException(_ exception: SiteProtectionException) async throws {
        let db = try await requireDatabase()
        try await db.upsertSiteException(exception)
    }

    public func deleteSiteException(spaceID: UUID, host: String) async throws {
        let db = try await requireDatabase()
        try await db.deleteSiteException(spaceID: spaceID, host: host)
    }

    public func listSiteExceptions(spaceID: UUID) async throws -> [SiteProtectionException] {
        let db = try await requireDatabase()
        return try await db.listSiteExceptions(spaceID: spaceID)
    }

    public func upsertSpace(_ space: BrowserSpace) async throws {
        let db = try await requireDatabase()
        try await db.upsertSpace(space)
    }

    public func deleteSpace(spaceID: UUID, fallbackActiveSpaceID: UUID) async throws {
        let db = try await requireDatabase()
        try await db.deleteSpace(spaceID: spaceID, fallbackActiveSpaceID: fallbackActiveSpaceID)
    }

    public func spaceDataCounts(
        spaceID: UUID
    ) async throws -> (bookmarkCount: Int, historyCount: Int, downloadCount: Int, exceptionCount: Int) {
        let db = try await requireDatabase()
        return try await db.spaceDataCounts(spaceID: spaceID)
    }

    // MARK: - Internal Helper

    private func requireDatabase() async throws -> BrowserDatabase {
        if isClosed {
            throw StorageRuntimeError.unavailable("Browser storage is closed.")
        }
        if let database {
            return database
        }
        if case .initializing = state {
            _ = await initializeStorageIfNeeded()
        }
        if let database, !isClosed {
            return database
        }
        switch state {
        case .degradedTemporary(_, let reason, _):
            throw StorageRuntimeError.unavailable(reason)
        case .initializing:
            throw StorageRuntimeError.unavailable("Browser storage has not finished initializing.")
        case .ready, .recovered:
            throw StorageRuntimeError.unavailable("Browser storage is closed.")
        }
    }
}
