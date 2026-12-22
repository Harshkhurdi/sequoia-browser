import Foundation
import GRDB

public enum BrowserDatabaseError: Error, Sendable, Equatable {
    case corruptDatabase(String)
    case walModeUnavailable(String)
    case foreignKeysDisabled
    case corruptBackupFailed(String)
    case invalidRecord(String)
}

/// GRDB-backed asynchronous SQLite storage engine implementing Storage Contract B.
///
/// Guarantees:
/// - `DatabasePool` in WAL mode with `PRAGMA foreign_keys = ON` enforced on every connection.
/// - All SQLite reads and writes execute asynchronously off `@MainActor`.
/// - Transactional FTS5 index maintenance (`history_fts`, `bookmark_fts`) inside the same write
///   transaction as base-table mutations, without SQLite triggers or `trusted_schema`.
/// - Fixed parameterized FTS5 `MATCH` queries scoped by `spaceId` before ordering and limiting.
/// - Corrupt database preservation (never silently deletes or overwrites corrupt user data).
/// - Strict private browsing exclusion (never persists private downloads, tabs, or auth secrets).
public actor BrowserDatabase: BrowserStorageManaging {
    public let databaseURL: URL
    public let recoveryNotice: DatabaseRecoveryNotice?

    private let dbPool: DatabasePool

    // MARK: - Default Path Resolution

    /// Resolves the SQLite database file path without creating directories on disk.
    public static func defaultDatabaseURL(for runtime: RuntimeEnvironment) -> URL {
        runtime.storageDirectoryURL().appendingPathComponent("sequoia.sqlite", isDirectory: false)
    }

    // MARK: - Initialization & Corrupt Database Recovery

    /// Opens and migrates the database at `databaseURL`, verifying WAL mode, foreign keys,
    /// and SQLite integrity before returning. Throws on corruption or migration failure.
    public init(
        databaseURL: URL,
        migrator: DatabaseMigrator? = nil,
        fileManager: FileManager = .default
    ) throws {
        let activeMigrator = migrator ?? Self.makeMigrator()
        let pool = try Self.openValidatedPool(
            at: databaseURL,
            migrator: activeMigrator,
            fileManager: fileManager
        )
        self.databaseURL = databaseURL
        self.dbPool = pool
        self.recoveryNotice = nil
    }

    private init(
        databaseURL: URL,
        dbPool: DatabasePool,
        recoveryNotice: DatabaseRecoveryNotice?
    ) {
        self.databaseURL = databaseURL
        self.dbPool = dbPool
        self.recoveryNotice = recoveryNotice
    }

    /// Opens the database at `databaseURL`, or—if an existing database file is corrupt—preserves
    /// the original corrupt file (alongside any `-wal` and `-shm` siblings) at a timestamped backup
    /// path in the same directory and initializes a clean replacement (or temporary session).
    public static func openOrRecover(
        at databaseURL: URL,
        preferTemporaryFallback: Bool = false,
        fileManager: FileManager = .default
    ) throws -> BrowserDatabase {
        let migrator = makeMigrator()
        do {
            let pool = try openValidatedPool(
                at: databaseURL,
                migrator: migrator,
                fileManager: fileManager
            )
            return BrowserDatabase(
                databaseURL: databaseURL,
                dbPool: pool,
                recoveryNotice: nil
            )
        } catch let openError {
            guard fileManager.fileExists(atPath: databaseURL.path) else {
                throw openError
            }

            let backupURL = try preserveCorruptDatabase(at: databaseURL, fileManager: fileManager)

            if !preferTemporaryFallback {
                do {
                    let recoveredPool = try openValidatedPool(
                        at: databaseURL,
                        migrator: migrator,
                        fileManager: fileManager
                    )
                    let notice = DatabaseRecoveryNotice(
                        corruptBackupURL: backupURL,
                        reason: "The existing browser database failed integrity verification and was preserved at a backup file. A clean database was created.",
                        usingTemporarySession: false
                    )
                    return BrowserDatabase(
                        databaseURL: databaseURL,
                        dbPool: recoveredPool,
                        recoveryNotice: notice
                    )
                } catch {
                    // Fall through to disposable temporary session below.
                }
            }

            let tempDirectory = fileManager.temporaryDirectory
                .appendingPathComponent("SequoiaBrowserRecovery", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            let tempURL = tempDirectory.appendingPathComponent("sequoia-temp.sqlite", isDirectory: false)
            let tempPool = try openValidatedPool(
                at: tempURL,
                migrator: migrator,
                fileManager: fileManager
            )
            let notice = DatabaseRecoveryNotice(
                corruptBackupURL: backupURL,
                reason: "The existing browser database could not be opened and was preserved at a backup file. Running in a clean temporary session.",
                usingTemporarySession: true
            )
            return BrowserDatabase(
                databaseURL: tempURL,
                dbPool: tempPool,
                recoveryNotice: notice
            )
        }
    }

    // MARK: - GRDB Configuration & Migrations

    private static func makeConfiguration() -> Configuration {
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.label = "local.sequoia.browser.sqlite"
        // Privacy: never leak statement arguments (URLs, titles, queries) in error descriptions.
        config.publicStatementArguments = false
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try db.execute(sql: "PRAGMA busy_timeout = 5000")
        }
        return config
    }

    /// Builds the full production `DatabaseMigrator` (`v1_initial_schema` + `v2_fts_backfill`)
    /// with optional additional migrations (used in tests for rollback verification).
    public static func makeMigrator(
        extraMigrations: [(String, @Sendable (Database) throws -> Void)] = []
    ) -> DatabaseMigrator {
        var migrator = makeSchemaOnlyMigrator()

        migrator.registerMigration("v2_fts_backfill", foreignKeyChecks: .immediate) { db in
            try Self.rebuildFTSIndexesInTransaction(db)
        }

        for (identifier, migration) in extraMigrations {
            migrator.registerMigration(identifier, foreignKeyChecks: .immediate, migrate: migration)
        }

        return migrator
    }

    /// Builds a migrator containing only `v1_initial_schema` (useful for testing `v2_fts_backfill`
    /// backfill behavior against pre-populated base tables).
    public static func makeSchemaOnlyMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.eraseDatabaseOnSchemaChange = false

        migrator.registerMigration("v1_initial_schema", foreignKeyChecks: .immediate) { db in
            try db.execute(sql: """
                CREATE TABLE spaces (
                    id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    dotColorHexDark TEXT NOT NULL,
                    dotColorHexLight TEXT NOT NULL,
                    sortOrder INTEGER NOT NULL
                )
                """)

            try db.execute(sql: """
                CREATE TABLE global_pins (
                    id TEXT PRIMARY KEY NOT NULL,
                    url TEXT NOT NULL UNIQUE,
                    title TEXT NOT NULL,
                    sortOrder INTEGER NOT NULL
                )
                """)

            try db.execute(sql: """
                CREATE TABLE saved_tabs (
                    id TEXT PRIMARY KEY NOT NULL,
                    spaceId TEXT NOT NULL REFERENCES spaces(id) ON DELETE CASCADE,
                    pinId TEXT REFERENCES global_pins(id) ON DELETE SET NULL,
                    title TEXT NOT NULL,
                    url TEXT,
                    sortOrder INTEGER NOT NULL,
                    lastActiveAt REAL NOT NULL,
                    UNIQUE(spaceId, id),
                    UNIQUE(spaceId, pinId)
                )
                """)

            try db.execute(sql: """
                CREATE TABLE selected_tabs (
                    spaceId TEXT PRIMARY KEY NOT NULL,
                    tabId TEXT NOT NULL,
                    FOREIGN KEY(spaceId, tabId) REFERENCES saved_tabs(spaceId, id) ON DELETE CASCADE
                )
                """)

            try db.execute(sql: """
                CREATE TABLE session_state (
                    singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
                    activeSpaceId TEXT NOT NULL REFERENCES spaces(id) ON DELETE CASCADE
                )
                """)

            try db.execute(sql: """
                CREATE TABLE history_entries (
                    id INTEGER PRIMARY KEY,
                    spaceId TEXT NOT NULL REFERENCES spaces(id) ON DELETE CASCADE,
                    url TEXT NOT NULL,
                    title TEXT NOT NULL,
                    visitCount INTEGER NOT NULL DEFAULT 1,
                    lastVisitedAt REAL NOT NULL,
                    UNIQUE(spaceId, url)
                )
                """)

            try db.execute(sql: """
                CREATE TABLE bookmarks (
                    id INTEGER PRIMARY KEY,
                    spaceId TEXT NOT NULL REFERENCES spaces(id) ON DELETE CASCADE,
                    title TEXT NOT NULL,
                    url TEXT NOT NULL,
                    isStartFavorite INTEGER NOT NULL DEFAULT 0,
                    sortOrder INTEGER NOT NULL DEFAULT 0,
                    createdAt REAL NOT NULL,
                    UNIQUE(spaceId, url)
                )
                """)

            try db.execute(sql: """
                CREATE TABLE downloads (
                    id TEXT PRIMARY KEY NOT NULL,
                    spaceId TEXT NOT NULL REFERENCES spaces(id) ON DELETE CASCADE,
                    filename TEXT NOT NULL,
                    sourceOrigin TEXT,
                    destinationBookmark BLOB,
                    totalBytes INTEGER,
                    receivedBytes INTEGER NOT NULL DEFAULT 0,
                    startedAt REAL NOT NULL,
                    state TEXT NOT NULL CHECK(state IN ('inProgress','completed','failed','cancelled'))
                )
                """)

            try db.execute(sql: """
                CREATE VIRTUAL TABLE history_fts USING fts5(title, url, tokenize='unicode61')
                """)

            try db.execute(sql: """
                CREATE VIRTUAL TABLE bookmark_fts USING fts5(title, url, tokenize='unicode61')
                """)

            // Secondary indexes for Space-scoped ordered lookups.
            try db.execute(sql: """
                CREATE INDEX idx_saved_tabs_space_sort
                ON saved_tabs(spaceId, sortOrder)
                """)
            try db.execute(sql: """
                CREATE INDEX idx_history_entries_space_visited
                ON history_entries(spaceId, lastVisitedAt DESC)
                """)
            try db.execute(sql: """
                CREATE INDEX idx_bookmarks_space_favorite_sort
                ON bookmarks(spaceId, isStartFavorite DESC, sortOrder ASC)
                """)
            try db.execute(sql: """
                CREATE INDEX idx_downloads_space_started
                ON downloads(spaceId, startedAt DESC)
                """)

            // Seed default Spaces preserving deterministic UUIDs from Phase 1.
            let existingSpaceCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM spaces") ?? 0
            if existingSpaceCount == 0 {
                for seed in BrowserSpace.defaultSeeds {
                    try db.execute(
                        sql: """
                        INSERT INTO spaces(id, name, dotColorHexDark, dotColorHexLight, sortOrder)
                        VALUES (?, ?, ?, ?, ?)
                        """,
                        arguments: [
                            seed.id.uuidString,
                            seed.name,
                            seed.dotColorHexDark,
                            seed.dotColorHexLight,
                            seed.sortOrder,
                        ]
                    )
                }
            }
        }

        return migrator
    }

    private static let sqlite3HeaderMagic = Data("SQLite format 3\0".utf8)
    private static let sqliteWALHeaderMagicLE = Data([0x37, 0x7F, 0x06, 0x82])
    private static let sqliteWALHeaderMagicBE = Data([0x37, 0x7F, 0x06, 0x83])

    /// Pure read-only pre-flight check executed BEFORE opening SQLite read-write so SQLite
    /// never mutates, truncates, or unlinks corrupt database or `-wal` sidecar files prior to backup.
    private static func validateSQLiteHeadersIfPresent(
        at databaseURL: URL,
        fileManager: FileManager
    ) throws {
        if fileManager.fileExists(atPath: databaseURL.path) {
            let attributes = try fileManager.attributesOfItem(atPath: databaseURL.path)
            let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            if fileSize > 0 {
                guard fileSize >= 100 else {
                    throw BrowserDatabaseError.corruptDatabase("Truncated SQLite database header")
                }
                let handle = try FileHandle(forReadingFrom: databaseURL)
                defer { try? handle.close() }
                let header = try handle.read(upToCount: 16) ?? Data()
                guard header == sqlite3HeaderMagic else {
                    throw BrowserDatabaseError.corruptDatabase("Invalid SQLite database header")
                }
            }
        }

        let walURL = URL(fileURLWithPath: databaseURL.path + "-wal")
        if fileManager.fileExists(atPath: walURL.path) {
            let walAttributes = try fileManager.attributesOfItem(atPath: walURL.path)
            let walSize = (walAttributes[.size] as? NSNumber)?.int64Value ?? 0
            if walSize > 0 {
                guard walSize >= 32 else {
                    throw BrowserDatabaseError.corruptDatabase("Truncated SQLite WAL sidecar")
                }
                let walHandle = try FileHandle(forReadingFrom: walURL)
                defer { try? walHandle.close() }
                let walMagic = try walHandle.read(upToCount: 4) ?? Data()
                guard walMagic == sqliteWALHeaderMagicLE || walMagic == sqliteWALHeaderMagicBE else {
                    throw BrowserDatabaseError.corruptDatabase("Invalid SQLite WAL sidecar header")
                }
            }
        }
    }

    private static func openValidatedPool(
        at databaseURL: URL,
        migrator: DatabaseMigrator,
        fileManager: FileManager
    ) throws -> DatabasePool {
        let parentDirectory = databaseURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)

        // Validate headers read-only before SQLite opens or touches `.sqlite` / `-wal` / `-shm`.
        try validateSQLiteHeadersIfPresent(at: databaseURL, fileManager: fileManager)

        let pool = try DatabasePool(path: databaseURL.path, configuration: makeConfiguration())
        do {
            // Verify SQLite structural integrity before running migrations.
            let quickCheck: String? = try pool.read { db in
                try String.fetchOne(db, sql: "PRAGMA quick_check(1)")
            }
            guard quickCheck?.lowercased() == "ok" else {
                throw BrowserDatabaseError.corruptDatabase(quickCheck ?? "quick_check failed")
            }

            // Verify WAL mode is active.
            let journalMode: String? = try pool.read { db in
                try String.fetchOne(db, sql: "PRAGMA journal_mode")
            }
            guard journalMode?.lowercased() == "wal" else {
                throw BrowserDatabaseError.walModeUnavailable(journalMode ?? "unknown")
            }

            // Verify foreign_keys is enabled on both reader and writer connections.
            let readerFK: Int? = try pool.read { db in
                try Int.fetchOne(db, sql: "PRAGMA foreign_keys")
            }
            let writerFK: Int? = try pool.write { db in
                try Int.fetchOne(db, sql: "PRAGMA foreign_keys")
            }
            guard readerFK == 1, writerFK == 1 else {
                throw BrowserDatabaseError.foreignKeysDisabled
            }

            try migrator.migrate(pool)
            return pool
        } catch {
            try? pool.close()
            throw error
        }
    }

    private static func preserveCorruptDatabase(
        at databaseURL: URL,
        fileManager: FileManager
    ) throws -> URL {
        let directory = databaseURL.deletingLastPathComponent()
        let ext = databaseURL.pathExtension
        let stem = databaseURL.deletingPathExtension().lastPathComponent
        let timestamp = formattedBackupTimestamp()

        var backupURL: URL?
        for attempt in 0..<100 {
            let suffix = attempt == 0 ? timestamp : "\(timestamp)-\(attempt)"
            let filename = ext.isEmpty
                ? "\(stem).corrupt-\(suffix)"
                : "\(stem).corrupt-\(suffix).\(ext)"
            let candidate = directory.appendingPathComponent(filename, isDirectory: false)
            if !fileManager.fileExists(atPath: candidate.path) {
                backupURL = candidate
                break
            }
        }

        guard let destinationURL = backupURL else {
            throw BrowserDatabaseError.corruptBackupFailed("Unable to allocate unique backup path")
        }

        // Preserve original corrupt file (move, or copy as fallback; never delete without backup).
        do {
            try fileManager.moveItem(at: databaseURL, to: destinationURL)
        } catch {
            try fileManager.copyItem(at: databaseURL, to: destinationURL)
            guard fileManager.fileExists(atPath: destinationURL.path) else {
                throw BrowserDatabaseError.corruptBackupFailed("Backup copy verification failed")
            }
            try? fileManager.removeItem(at: databaseURL)
        }

        // Preserve any sibling WAL and SHM files alongside the corrupt backup so the fresh DB starts clean.
        for sidecarSuffix in ["-wal", "-shm"] {
            let sourceSidecar = URL(fileURLWithPath: databaseURL.path + sidecarSuffix)
            guard fileManager.fileExists(atPath: sourceSidecar.path) else { continue }
            let backupSidecar = URL(fileURLWithPath: destinationURL.path + sidecarSuffix)
            do {
                try fileManager.moveItem(at: sourceSidecar, to: backupSidecar)
            } catch {
                try? fileManager.copyItem(at: sourceSidecar, to: backupSidecar)
                if fileManager.fileExists(atPath: backupSidecar.path) {
                    try? fileManager.removeItem(at: sourceSidecar)
                }
            }
        }

        return destinationURL
    }

    private static func formattedBackupTimestamp(date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withYear, .withMonth, .withDay, .withTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date).replacingOccurrences(of: ":", with: "")
    }

    // MARK: - Session Persistence (Atomic)

    public func loadSessionSnapshot() async throws -> SessionSnapshot? {
        try await dbPool.read { db in
            guard let activeSpaceIDString = try String.fetchOne(
                db,
                sql: "SELECT activeSpaceId FROM session_state WHERE singleton = 1"
            ),
            let activeSpaceID = UUID(uuidString: activeSpaceIDString) else {
                return nil
            }

            let spaceRows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, name, dotColorHexDark, dotColorHexLight, sortOrder
                FROM spaces
                ORDER BY sortOrder ASC, id ASC
                """
            )
            let spaces: [BrowserSpace] = spaceRows.compactMap { row in
                let idString: String? = row["id"]
                guard let idString, let id = UUID(uuidString: idString) else {
                    return nil
                }
                return BrowserSpace(
                    id: id,
                    name: row["name"],
                    dotColorHexDark: row["dotColorHexDark"],
                    dotColorHexLight: row["dotColorHexLight"],
                    sortOrder: row["sortOrder"]
                )
            }
            guard !spaces.isEmpty else {
                return nil
            }

            let pinRows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, url, title, sortOrder
                FROM global_pins
                ORDER BY sortOrder ASC, id ASC
                """
            )
            let globalPins: [GlobalPin] = pinRows.compactMap { row in
                let idString: String? = row["id"]
                guard let idString, let id = UUID(uuidString: idString) else {
                    return nil
                }
                return GlobalPin(
                    id: id,
                    url: row["url"],
                    title: row["title"],
                    sortOrder: row["sortOrder"]
                )
            }

            let tabRows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, spaceId, pinId, title, url, sortOrder, lastActiveAt
                FROM saved_tabs
                ORDER BY spaceId ASC, sortOrder ASC, id ASC
                """
            )
            let savedTabs: [SavedTabRecord] = tabRows.compactMap { row in
                let idString: String? = row["id"]
                let spaceIDString: String? = row["spaceId"]
                guard let idString,
                      let id = UUID(uuidString: idString),
                      let spaceIDString,
                      let spaceID = UUID(uuidString: spaceIDString) else {
                    return nil
                }
                let pinIDString: String? = row["pinId"]
                let pinID = pinIDString.flatMap(UUID.init(uuidString:))
                let url: String? = row["url"]
                let lastActiveTimestamp: Double = row["lastActiveAt"]
                return SavedTabRecord(
                    id: id,
                    spaceID: spaceID,
                    pinID: pinID,
                    title: row["title"],
                    url: url,
                    sortOrder: row["sortOrder"],
                    lastActiveAt: Date(timeIntervalSince1970: lastActiveTimestamp)
                )
            }

            let selectedRows = try Row.fetchAll(
                db,
                sql: "SELECT spaceId, tabId FROM selected_tabs"
            )
            var selectedTabBySpace: [UUID: UUID] = [:]
            for row in selectedRows {
                let spaceIDString: String? = row["spaceId"]
                let tabIDString: String? = row["tabId"]
                if let spaceIDString,
                   let tabIDString,
                   let spaceID = UUID(uuidString: spaceIDString),
                   let tabID = UUID(uuidString: tabIDString) {
                    selectedTabBySpace[spaceID] = tabID
                }
            }

            return SessionSnapshot(
                spaces: spaces,
                globalPins: globalPins,
                savedTabs: savedTabs,
                selectedTabBySpace: selectedTabBySpace,
                activeSpaceID: activeSpaceID
            )
        }
    }

    public func saveSessionSnapshot(_ snapshot: SessionSnapshot) async throws {
        try await dbPool.write { db in
            // 1. Upsert spaces (preserving deterministic seed UUIDs).
            let spacesToPersist = snapshot.spaces.isEmpty ? BrowserSpace.defaultSeeds : snapshot.spaces
            for space in spacesToPersist {
                try db.execute(
                    sql: """
                    INSERT INTO spaces(id, name, dotColorHexDark, dotColorHexLight, sortOrder)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        name = excluded.name,
                        dotColorHexDark = excluded.dotColorHexDark,
                        dotColorHexLight = excluded.dotColorHexLight,
                        sortOrder = excluded.sortOrder
                    """,
                    arguments: [
                        space.id.uuidString,
                        space.name,
                        space.dotColorHexDark,
                        space.dotColorHexLight,
                        space.sortOrder,
                    ]
                )
            }
            let persistedSpaceIDs = Set(spacesToPersist.map(\.id))

            // 2. Filter, clean obsolete global_pins, and upsert valid pins.
            var seenPinURLs = Set<String>()
            var validPins: [GlobalPin] = []
            for pin in snapshot.globalPins {
                guard PrivacyBoundary.isEligibleForSharedPin(url: URL(string: pin.url)) else {
                    continue
                }
                guard seenPinURLs.insert(pin.url).inserted else {
                    continue
                }
                validPins.append(pin)
            }

            let validPinIDStrings = Set(validPins.map { $0.id.uuidString })
            let existingPinRows = try Row.fetchAll(db, sql: "SELECT id, url FROM global_pins")
            for row in existingPinRows {
                let existingID: String = row["id"]
                let existingURL: String = row["url"]
                let collidesWithDifferentPin = validPins.contains {
                    $0.url == existingURL && $0.id.uuidString != existingID
                }
                if !validPinIDStrings.contains(existingID) || collidesWithDifferentPin {
                    try db.execute(
                        sql: "DELETE FROM global_pins WHERE id = ?",
                        arguments: [existingID]
                    )
                }
            }

            for pin in validPins {
                try db.execute(
                    sql: """
                    INSERT INTO global_pins(id, url, title, sortOrder)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        url = excluded.url,
                        title = excluded.title,
                        sortOrder = excluded.sortOrder
                    """,
                    arguments: [
                        pin.id.uuidString,
                        pin.url,
                        pin.title,
                        pin.sortOrder,
                    ]
                )
            }
            let validPinIDs = Set(validPins.map(\.id))

            // 3. Clear selected_tabs for persisted spaces before mutating saved_tabs.
            for spaceID in persistedSpaceIDs {
                try db.execute(
                    sql: "DELETE FROM selected_tabs WHERE spaceId = ?",
                    arguments: [spaceID.uuidString]
                )
            }

            // Prepare validated tabs (keeping stable IDs, valid Space refs, and unique (spaceId, pinId)).
            var usedSpacePinPairs = Set<String>()
            var tabsToPersist: [SavedTabRecord] = []
            for tab in snapshot.savedTabs {
                guard persistedSpaceIDs.contains(tab.spaceID) else { continue }

                var resolvedPinID: UUID? = nil
                if let pinID = tab.pinID, validPinIDs.contains(pinID) {
                    let pairKey = "\(tab.spaceID.uuidString)|\(pinID.uuidString)"
                    if usedSpacePinPairs.insert(pairKey).inserted {
                        resolvedPinID = pinID
                    }
                }

                // Never persist auth callback secrets to disk.
                let safeURL: String?
                if let rawURL = tab.url {
                    safeURL = PrivacyBoundary.containsAuthSecret(inURLString: rawURL) ? nil : rawURL
                } else {
                    safeURL = nil
                }

                tabsToPersist.append(
                    SavedTabRecord(
                        id: tab.id,
                        spaceID: tab.spaceID,
                        pinID: resolvedPinID,
                        title: tab.title,
                        url: safeURL,
                        sortOrder: tab.sortOrder,
                        lastActiveAt: tab.lastActiveAt
                    )
                )
            }

            let incomingTabIDStrings = Set(tabsToPersist.map { $0.id.uuidString })

            // Clean obsolete saved_tabs in persisted spaces and clear transient pinId conflicts.
            for spaceID in persistedSpaceIDs {
                let existingTabIDs = try String.fetchAll(
                    db,
                    sql: "SELECT id FROM saved_tabs WHERE spaceId = ?",
                    arguments: [spaceID.uuidString]
                )
                for existingID in existingTabIDs where !incomingTabIDStrings.contains(existingID) {
                    try db.execute(
                        sql: "DELETE FROM saved_tabs WHERE id = ?",
                        arguments: [existingID]
                    )
                }
                try db.execute(
                    sql: "UPDATE saved_tabs SET pinId = NULL WHERE spaceId = ?",
                    arguments: [spaceID.uuidString]
                )
            }

            var persistedTabPairs = Set<String>()
            for tab in tabsToPersist {
                try db.execute(
                    sql: """
                    INSERT INTO saved_tabs(id, spaceId, pinId, title, url, sortOrder, lastActiveAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        spaceId = excluded.spaceId,
                        pinId = excluded.pinId,
                        title = excluded.title,
                        url = excluded.url,
                        sortOrder = excluded.sortOrder,
                        lastActiveAt = excluded.lastActiveAt
                    """,
                    arguments: [
                        tab.id.uuidString,
                        tab.spaceID.uuidString,
                        tab.pinID?.uuidString,
                        tab.title,
                        tab.url,
                        tab.sortOrder,
                        tab.lastActiveAt.timeIntervalSince1970,
                    ]
                )
                persistedTabPairs.insert("\(tab.spaceID.uuidString)|\(tab.id.uuidString)")
            }

            // 4. Validate and insert selected_tabs LAST so every (spaceId, tabId) FK is guaranteed valid.
            for (spaceID, tabID) in snapshot.selectedTabBySpace {
                let pairKey = "\(spaceID.uuidString)|\(tabID.uuidString)"
                guard persistedSpaceIDs.contains(spaceID), persistedTabPairs.contains(pairKey) else {
                    continue
                }
                try db.execute(
                    sql: """
                    INSERT INTO selected_tabs(spaceId, tabId)
                    VALUES (?, ?)
                    ON CONFLICT(spaceId) DO UPDATE SET tabId = excluded.tabId
                    """,
                    arguments: [spaceID.uuidString, tabID.uuidString]
                )
            }

            // 5. Upsert singleton session_state with validated activeSpaceId.
            let resolvedActiveSpaceID: UUID
            if persistedSpaceIDs.contains(snapshot.activeSpaceID) {
                resolvedActiveSpaceID = snapshot.activeSpaceID
            } else {
                resolvedActiveSpaceID = spacesToPersist[0].id
            }

            try db.execute(
                sql: """
                INSERT INTO session_state(singleton, activeSpaceId)
                VALUES (1, ?)
                ON CONFLICT(singleton) DO UPDATE SET activeSpaceId = excluded.activeSpaceId
                """,
                arguments: [resolvedActiveSpaceID.uuidString]
            )
        }
    }

    // MARK: - History & Transactional FTS5

    public func recordHistoryVisit(
        spaceID: UUID,
        url: String,
        title: String,
        visitedAt: Date
    ) async throws {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PrivacyBoundary.isEligibleForPersistence(urlString: trimmedURL) else {
            return
        }

        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle = cleanedTitle.isEmpty ? trimmedURL : cleanedTitle
        let timestamp = visitedAt.timeIntervalSince1970

        try await dbPool.write { db in
            let rowID: Int64
            if let existingID = try Int64.fetchOne(
                db,
                sql: "SELECT id FROM history_entries WHERE spaceId = ? AND url = ?",
                arguments: [spaceID.uuidString, trimmedURL]
            ) {
                try db.execute(
                    sql: """
                    UPDATE history_entries
                    SET title = ?, visitCount = visitCount + 1, lastVisitedAt = ?
                    WHERE id = ?
                    """,
                    arguments: [effectiveTitle, timestamp, existingID]
                )
                rowID = existingID
            } else {
                try db.execute(
                    sql: """
                    INSERT INTO history_entries(spaceId, url, title, visitCount, lastVisitedAt)
                    VALUES (?, ?, ?, 1, ?)
                    """,
                    arguments: [spaceID.uuidString, trimmedURL, effectiveTitle, timestamp]
                )
                rowID = db.lastInsertedRowID
            }

            // Transactional FTS5 index maintenance using the exact integer rowid.
            try db.execute(
                sql: "DELETE FROM history_fts WHERE rowid = ?",
                arguments: [rowID]
            )
            try db.execute(
                sql: "INSERT INTO history_fts(rowid, title, url) VALUES (?, ?, ?)",
                arguments: [rowID, effectiveTitle, trimmedURL]
            )
        }
    }

    public func listRecentHistory(spaceID: UUID, limit: Int) async throws -> [HistoryRecord] {
        guard limit > 0 else { return [] }
        return try await dbPool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, spaceId, url, title, visitCount, lastVisitedAt
                FROM history_entries
                WHERE spaceId = ?
                ORDER BY lastVisitedAt DESC, id DESC
                LIMIT ?
                """,
                arguments: [spaceID.uuidString, limit]
            )
            return rows.compactMap(Self.decodeHistoryRecord(from:))
        }
    }

    public func searchHistory(spaceID: UUID, query: String, limit: Int) async throws -> [HistoryRecord] {
        guard limit > 0, let matchExpression = FTSQueryBuilder.buildMatchExpression(for: query) else {
            return []
        }

        return try await dbPool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT h.id, h.spaceId, h.url, h.title, h.visitCount, h.lastVisitedAt
                FROM history_fts
                JOIN history_entries h ON h.id = history_fts.rowid
                WHERE history_fts MATCH ? AND h.spaceId = ?
                ORDER BY bm25(history_fts), h.lastVisitedAt DESC
                LIMIT ?
                """,
                arguments: [matchExpression, spaceID.uuidString, limit]
            )
            return rows.compactMap(Self.decodeHistoryRecord(from:))
        }
    }

    // MARK: - Bookmarks, Start Favorites & Transactional FTS5

    public func upsertBookmark(_ bookmark: BookmarkRecord) async throws -> BookmarkRecord {
        let trimmedURL = bookmark.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            throw BrowserDatabaseError.invalidRecord("Bookmark URL cannot be empty")
        }

        let cleanedTitle = bookmark.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle = cleanedTitle.isEmpty ? trimmedURL : cleanedTitle

        return try await dbPool.write { db in
            let rowID: Int64
            let existingBySpaceURL = try Int64.fetchOne(
                db,
                sql: "SELECT id FROM bookmarks WHERE spaceId = ? AND url = ?",
                arguments: [bookmark.spaceID.uuidString, trimmedURL]
            )

            if let existingID = existingBySpaceURL {
                try db.execute(
                    sql: """
                    UPDATE bookmarks
                    SET title = ?, isStartFavorite = ?, sortOrder = ?
                    WHERE id = ?
                    """,
                    arguments: [
                        effectiveTitle,
                        bookmark.isStartFavorite ? 1 : 0,
                        bookmark.sortOrder,
                        existingID,
                    ]
                )
                rowID = existingID
            } else if let explicitID = bookmark.id,
                      try Int64.fetchOne(db, sql: "SELECT id FROM bookmarks WHERE id = ?", arguments: [explicitID]) != nil {
                try db.execute(
                    sql: """
                    UPDATE bookmarks
                    SET title = ?, url = ?, isStartFavorite = ?, sortOrder = ?
                    WHERE id = ?
                    """,
                    arguments: [
                        effectiveTitle,
                        trimmedURL,
                        bookmark.isStartFavorite ? 1 : 0,
                        bookmark.sortOrder,
                        explicitID,
                    ]
                )
                rowID = explicitID
            } else {
                try db.execute(
                    sql: """
                    INSERT INTO bookmarks(spaceId, title, url, isStartFavorite, sortOrder, createdAt)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        bookmark.spaceID.uuidString,
                        effectiveTitle,
                        trimmedURL,
                        bookmark.isStartFavorite ? 1 : 0,
                        bookmark.sortOrder,
                        bookmark.createdAt.timeIntervalSince1970,
                    ]
                )
                rowID = db.lastInsertedRowID
            }

            // Transactional FTS5 maintenance inside the exact same write transaction.
            try db.execute(
                sql: "DELETE FROM bookmark_fts WHERE rowid = ?",
                arguments: [rowID]
            )
            try db.execute(
                sql: "INSERT INTO bookmark_fts(rowid, title, url) VALUES (?, ?, ?)",
                arguments: [rowID, effectiveTitle, trimmedURL]
            )

            return BookmarkRecord(
                id: rowID,
                spaceID: bookmark.spaceID,
                title: effectiveTitle,
                url: trimmedURL,
                isStartFavorite: bookmark.isStartFavorite,
                sortOrder: bookmark.sortOrder,
                createdAt: bookmark.createdAt
            )
        }
    }

    public func deleteBookmark(id: Int64) async throws {
        try await dbPool.write { db in
            // Always delete FTS row BEFORE deleting the source row.
            try db.execute(
                sql: "DELETE FROM bookmark_fts WHERE rowid = ?",
                arguments: [id]
            )
            try db.execute(
                sql: "DELETE FROM bookmarks WHERE id = ?",
                arguments: [id]
            )
        }
    }

    public func deleteBookmarkByURL(spaceID: UUID, url: String) async throws {
        try await dbPool.write { db in
            // Always delete FTS rows BEFORE deleting source rows.
            try db.execute(
                sql: """
                DELETE FROM bookmark_fts
                WHERE rowid IN (SELECT id FROM bookmarks WHERE spaceId = ? AND url = ?)
                """,
                arguments: [spaceID.uuidString, url]
            )
            try db.execute(
                sql: "DELETE FROM bookmarks WHERE spaceId = ? AND url = ?",
                arguments: [spaceID.uuidString, url]
            )
        }
    }

    public func listBookmarks(spaceID: UUID) async throws -> [BookmarkRecord] {
        try await dbPool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, spaceId, title, url, isStartFavorite, sortOrder, createdAt
                FROM bookmarks
                WHERE spaceId = ?
                ORDER BY isStartFavorite DESC, sortOrder ASC, createdAt DESC, id DESC
                """,
                arguments: [spaceID.uuidString]
            )
            return rows.compactMap(Self.decodeBookmarkRecord(from:))
        }
    }

    public func listStartFavorites(spaceID: UUID) async throws -> [BookmarkRecord] {
        try await dbPool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, spaceId, title, url, isStartFavorite, sortOrder, createdAt
                FROM bookmarks
                WHERE spaceId = ? AND isStartFavorite = 1
                ORDER BY sortOrder ASC, id ASC
                """,
                arguments: [spaceID.uuidString]
            )
            return rows.compactMap(Self.decodeBookmarkRecord(from:))
        }
    }

    public func saveStartFavorites(spaceID: UUID, slots: [FavoriteSlot]) async throws {
        let nowTimestamp = Date().timeIntervalSince1970

        try await dbPool.write { db in
            // Reset current start-favorite markers for this Space without losing regular bookmarks.
            try db.execute(
                sql: "UPDATE bookmarks SET isStartFavorite = 0 WHERE spaceId = ? AND isStartFavorite = 1",
                arguments: [spaceID.uuidString]
            )

            let sortedSlots = slots.sorted { $0.slotIndex < $1.slotIndex }
            var seenURLs = Set<String>()

            for slot in sortedSlots {
                guard !slot.isEmpty, let rawURL = slot.url else { continue }
                let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedURL.isEmpty, seenURLs.insert(trimmedURL).inserted else { continue }

                let trimmedTitle = slot.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let effectiveTitle = trimmedTitle.isEmpty ? trimmedURL : trimmedTitle

                let rowID: Int64
                if let existingID = try Int64.fetchOne(
                    db,
                    sql: "SELECT id FROM bookmarks WHERE spaceId = ? AND url = ?",
                    arguments: [spaceID.uuidString, trimmedURL]
                ) {
                    try db.execute(
                        sql: """
                        UPDATE bookmarks
                        SET title = ?, isStartFavorite = 1, sortOrder = ?
                        WHERE id = ?
                        """,
                        arguments: [effectiveTitle, slot.slotIndex, existingID]
                    )
                    rowID = existingID
                } else {
                    try db.execute(
                        sql: """
                        INSERT INTO bookmarks(spaceId, title, url, isStartFavorite, sortOrder, createdAt)
                        VALUES (?, ?, ?, 1, ?, ?)
                        """,
                        arguments: [
                            spaceID.uuidString,
                            effectiveTitle,
                            trimmedURL,
                            slot.slotIndex,
                            nowTimestamp,
                        ]
                    )
                    rowID = db.lastInsertedRowID
                }

                // Keep bookmark_fts synchronized in the same write transaction.
                try db.execute(
                    sql: "DELETE FROM bookmark_fts WHERE rowid = ?",
                    arguments: [rowID]
                )
                try db.execute(
                    sql: "INSERT INTO bookmark_fts(rowid, title, url) VALUES (?, ?, ?)",
                    arguments: [rowID, effectiveTitle, trimmedURL]
                )
            }
        }
    }

    public func searchBookmarks(spaceID: UUID, query: String, limit: Int) async throws -> [BookmarkRecord] {
        guard limit > 0, let matchExpression = FTSQueryBuilder.buildMatchExpression(for: query) else {
            return []
        }

        return try await dbPool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT b.id, b.spaceId, b.title, b.url, b.isStartFavorite, b.sortOrder, b.createdAt
                FROM bookmark_fts
                JOIN bookmarks b ON b.id = bookmark_fts.rowid
                WHERE bookmark_fts MATCH ? AND b.spaceId = ?
                ORDER BY bm25(bookmark_fts), b.isStartFavorite DESC, b.sortOrder ASC, b.createdAt DESC
                LIMIT ?
                """,
                arguments: [matchExpression, spaceID.uuidString, limit]
            )
            return rows.compactMap(Self.decodeBookmarkRecord(from:))
        }
    }

    // MARK: - Downloads (Normal Spaces Only)

    public func upsertDownload(_ download: DownloadRecord) async throws {
        // Hard privacy boundary: NEVER persist private downloads to SQLite.
        guard !download.isPrivate, let spaceID = download.spaceID else {
            return
        }

        let safeFilename = PrivacyBoundary.sanitizeDownloadFilename(download.filename)

        try await dbPool.write { db in
            try db.execute(
                sql: """
                INSERT INTO downloads(
                    id, spaceId, filename, sourceOrigin, destinationBookmark,
                    totalBytes, receivedBytes, startedAt, state
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    filename = excluded.filename,
                    sourceOrigin = excluded.sourceOrigin,
                    destinationBookmark = excluded.destinationBookmark,
                    totalBytes = excluded.totalBytes,
                    receivedBytes = excluded.receivedBytes,
                    state = excluded.state
                """,
                arguments: [
                    download.id.uuidString,
                    spaceID.uuidString,
                    safeFilename,
                    download.sourceOrigin,
                    download.destinationBookmark,
                    download.totalBytes,
                    download.receivedBytes,
                    download.startedAt.timeIntervalSince1970,
                    download.state.rawValue,
                ]
            )
        }
    }

    public func listDownloads(spaceID: UUID) async throws -> [DownloadRecord] {
        try await dbPool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, spaceId, filename, sourceOrigin, destinationBookmark,
                       totalBytes, receivedBytes, startedAt, state
                FROM downloads
                WHERE spaceId = ?
                ORDER BY startedAt DESC
                """,
                arguments: [spaceID.uuidString]
            )
            return rows.compactMap { row in
                let idString: String? = row["id"]
                let spaceIDString: String? = row["spaceId"]
                let stateRaw: String? = row["state"]
                guard let idString,
                      let id = UUID(uuidString: idString),
                      let spaceIDString,
                      let decodedSpaceID = UUID(uuidString: spaceIDString),
                      let stateRaw,
                      let state = DownloadState(rawValue: stateRaw) else {
                    return nil
                }
                let startedAtTimestamp: Double = row["startedAt"]
                return DownloadRecord(
                    id: id,
                    spaceID: decodedSpaceID,
                    isPrivate: false,
                    filename: row["filename"],
                    sourceOrigin: row["sourceOrigin"],
                    destinationURL: nil,
                    destinationBookmark: row["destinationBookmark"],
                    totalBytes: row["totalBytes"],
                    receivedBytes: row["receivedBytes"],
                    startedAt: Date(timeIntervalSince1970: startedAtTimestamp),
                    state: state,
                    errorMessage: nil
                )
            }
        }
    }

    public func deleteDownload(id: UUID) async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: "DELETE FROM downloads WHERE id = ?",
                arguments: [id.uuidString]
            )
        }
    }

    // MARK: - Privacy Clearing & Space Deletion (FTS Deleted First)

    public func clearSpaceData(spaceID: UUID, clearHistory: Bool, clearDownloads: Bool) async throws {
        try await dbPool.write { db in
            if clearHistory {
                // Delete FTS index rows BEFORE deleting source history rows.
                try db.execute(
                    sql: """
                    DELETE FROM history_fts
                    WHERE rowid IN (SELECT id FROM history_entries WHERE spaceId = ?)
                    """,
                    arguments: [spaceID.uuidString]
                )
                try db.execute(
                    sql: "DELETE FROM history_entries WHERE spaceId = ?",
                    arguments: [spaceID.uuidString]
                )
            }

            if clearDownloads {
                try db.execute(
                    sql: "DELETE FROM downloads WHERE spaceId = ?",
                    arguments: [spaceID.uuidString]
                )
            }
        }
    }

    public func clearAllNormalData() async throws {
        try await dbPool.write { db in
            // Delete FTS index entries BEFORE deleting source rows.
            try db.execute(sql: "DELETE FROM history_fts")
            try db.execute(sql: "DELETE FROM bookmark_fts")

            try db.execute(sql: "DELETE FROM history_entries")
            try db.execute(sql: "DELETE FROM bookmarks")
            try db.execute(sql: "DELETE FROM downloads")
            try db.execute(sql: "DELETE FROM selected_tabs")
            try db.execute(sql: "DELETE FROM saved_tabs")
            try db.execute(sql: "DELETE FROM global_pins")
            try db.execute(sql: "DELETE FROM session_state")
        }
    }

    /// Deletes a Space and cleans up all associated FTS5 index rows BEFORE cascading source deletes.
    public func deleteSpace(id spaceID: UUID) async throws {
        try await dbPool.write { db in
            // Must remove FTS5 rows explicitly before ON DELETE CASCADE removes source rows.
            try db.execute(
                sql: """
                DELETE FROM history_fts
                WHERE rowid IN (SELECT id FROM history_entries WHERE spaceId = ?)
                """,
                arguments: [spaceID.uuidString]
            )
            try db.execute(
                sql: """
                DELETE FROM bookmark_fts
                WHERE rowid IN (SELECT id FROM bookmarks WHERE spaceId = ?)
                """,
                arguments: [spaceID.uuidString]
            )
            try db.execute(
                sql: "DELETE FROM spaces WHERE id = ?",
                arguments: [spaceID.uuidString]
            )
        }
    }

    // MARK: - Maintenance, Verification & Lifecycle Helpers

    public func journalMode() async throws -> String {
        try await dbPool.read { db in
            try String.fetchOne(db, sql: "PRAGMA journal_mode") ?? ""
        }
    }

    public func foreignKeysEnabled() async throws -> Bool {
        let readerEnabled = try await readConnectionForeignKeysEnabled()
        let writerEnabled = try await writeConnectionForeignKeysEnabled()
        return readerEnabled && writerEnabled
    }

    public func readConnectionForeignKeysEnabled() async throws -> Bool {
        try await dbPool.read { db in
            (try Int.fetchOne(db, sql: "PRAGMA foreign_keys")) == 1
        }
    }

    public func writeConnectionForeignKeysEnabled() async throws -> Bool {
        try await dbPool.write { db in
            (try Int.fetchOne(db, sql: "PRAGMA foreign_keys")) == 1
        }
    }

    public func ftsRowCounts() async throws -> (history: Int, bookmarks: Int) {
        try await dbPool.read { db in
            let historyCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM history_fts") ?? 0
            let bookmarkCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM bookmark_fts") ?? 0
            return (history: historyCount, bookmarks: bookmarkCount)
        }
    }

    public func rebuildFTSIndexes() async throws {
        try await dbPool.write { db in
            try Self.rebuildFTSIndexesInTransaction(db)
        }
    }

    public func applyMigrations(_ migrator: DatabaseMigrator) throws {
        try migrator.migrate(dbPool)
    }

    /// Executes a raw write block inside a transaction (intended for targeted migration/backfill tests).
    internal func executeTestWrite(_ updates: @Sendable @escaping (Database) throws -> Void) async throws {
        try await dbPool.write(updates)
    }

    public func close() throws {
        try dbPool.close()
    }

    // MARK: - Internal Helpers

    private static func rebuildFTSIndexesInTransaction(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM history_fts")
        try db.execute(sql: """
            INSERT INTO history_fts(rowid, title, url)
            SELECT id, title, url FROM history_entries
            """)
        try db.execute(sql: "DELETE FROM bookmark_fts")
        try db.execute(sql: """
            INSERT INTO bookmark_fts(rowid, title, url)
            SELECT id, title, url FROM bookmarks
            """)
    }

    private static func decodeHistoryRecord(from row: Row) -> HistoryRecord? {
        let spaceIDString: String? = row["spaceId"]
        guard let spaceIDString, let spaceID = UUID(uuidString: spaceIDString) else {
            return nil
        }
        let timestamp: Double = row["lastVisitedAt"]
        return HistoryRecord(
            id: row["id"],
            spaceID: spaceID,
            url: row["url"],
            title: row["title"],
            visitCount: row["visitCount"],
            lastVisitedAt: Date(timeIntervalSince1970: timestamp)
        )
    }

    private static func decodeBookmarkRecord(from row: Row) -> BookmarkRecord? {
        let spaceIDString: String? = row["spaceId"]
        guard let spaceIDString, let spaceID = UUID(uuidString: spaceIDString) else {
            return nil
        }
        let isFavoriteInt: Int = row["isStartFavorite"]
        let timestamp: Double = row["createdAt"]
        return BookmarkRecord(
            id: row["id"],
            spaceID: spaceID,
            title: row["title"],
            url: row["url"],
            isStartFavorite: isFavoriteInt != 0,
            sortOrder: row["sortOrder"],
            createdAt: Date(timeIntervalSince1970: timestamp)
        )
    }
}
