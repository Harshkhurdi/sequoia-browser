import CryptoKit
import Foundation
import GRDB

public enum BrowserDatabaseError: Error, Sendable, Equatable, LocalizedError {
    case openFailure(kind: DatabaseFailureKind, message: String)
    case corruptDatabase(String)
    case walModeUnavailable(String)
    case foreignKeysDisabled
    case corruptBackupFailed(String)
    case invalidRecord(String)

    public var failureKind: DatabaseFailureKind {
        switch self {
        case .openFailure(let kind, _):
            return kind
        case .corruptDatabase:
            return .confirmedCorruption
        case .corruptBackupFailed:
            return .backupFailed
        case .walModeUnavailable, .foreignKeysDisabled, .invalidRecord:
            return .migrationOrSchemaFailure
        }
    }

    public var errorDescription: String? {
        switch self {
        case .openFailure(_, let message):
            return message
        case .corruptDatabase(let detail):
            return "Database integrity check failed: \(detail)"
        case .walModeUnavailable(let mode):
            return "SQLite WAL journal mode is unavailable (observed: \(mode))."
        case .foreignKeysDisabled:
            return "SQLite foreign key enforcement could not be enabled."
        case .corruptBackupFailed(let detail):
            return "Could not safely back up the corrupt database: \(detail)"
        case .invalidRecord(let detail):
            return "Invalid storage record: \(detail)"
        }
    }
}

/// GRDB-backed asynchronous SQLite storage engine implementing Storage Contract B.
///
/// Guarantees:
/// - `DatabasePool` in WAL mode with `PRAGMA foreign_keys = ON` enforced on every connection.
/// - All SQLite reads and writes execute asynchronously off `@MainActor`.
/// - Transactional FTS5 index maintenance (`history_fts`, `bookmark_fts`) inside the same write
///   transaction as base-table mutations, without SQLite triggers or `trusted_schema`.
/// - Fixed parameterized FTS5 `MATCH` queries scoped by `spaceId` before ordering and limiting.
/// - Strict error classification (A01): ONLY confirmed corruption triggers backup & recreation;
///   transient lock/busy, permission, disk-full/I/O, and migration errors leave healthy DBs untouched.
/// - Verified SHA-256 backup with rollback across `.sqlite`, `-wal`, and `-shm` (A02).
/// - Strict private browsing & auth-secret exclusion across history, bookmarks, favorites, tabs, and downloads.
public actor BrowserDatabase: BrowserStorageManaging {
    public let databaseURL: URL
    public let recoveryNotice: DatabaseRecoveryNotice?

    private let dbPool: DatabasePool
    private var isClosed = false

    // MARK: - Default Path Resolution

    /// Resolves the SQLite database file path without creating directories on disk.
    public static func defaultDatabaseURL(for runtime: RuntimeEnvironment) -> URL {
        runtime.storageDirectoryURL().appendingPathComponent("sequoia.sqlite", isDirectory: false)
    }

    // MARK: - Error Classification (A01)

    /// Classifies an open/migration error to guarantee only `.confirmedCorruption` ever triggers
    /// backup-and-recreate recovery. Transient busy/locked, permission, I/O, and migration errors
    /// leave healthy user databases strictly untouched.
    public static func classifyOpenFailure(_ error: Error) -> DatabaseFailureKind {
        if let dbError = error as? BrowserDatabaseError {
            return dbError.failureKind
        }

        if let grdbError = error as? DatabaseError {
            switch grdbError.resultCode {
            case .SQLITE_CORRUPT, .SQLITE_NOTADB:
                return .confirmedCorruption
            case .SQLITE_BUSY, .SQLITE_LOCKED:
                return .busyOrLocked
            case .SQLITE_PERM, .SQLITE_READONLY, .SQLITE_AUTH, .SQLITE_CANTOPEN:
                return .permissionOrReadOnly
            case .SQLITE_FULL, .SQLITE_IOERR, .SQLITE_NOLFS, .SQLITE_NOMEM:
                return .diskFullOrIO
            case .SQLITE_ERROR, .SQLITE_SCHEMA, .SQLITE_CONSTRAINT, .SQLITE_MISMATCH, .SQLITE_FORMAT:
                return .migrationOrSchemaFailure
            default:
                return .unknown
            }
        }

        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileReadNoPermissionError,
                 NSFileWriteNoPermissionError,
                 NSFileWriteVolumeReadOnlyError:
                return .permissionOrReadOnly
            case NSFileWriteOutOfSpaceError,
                 NSFileReadUnknownError,
                 NSFileWriteUnknownError:
                return .diskFullOrIO
            default:
                break
            }
        } else if nsError.domain == NSPOSIXErrorDomain {
            switch Int32(nsError.code) {
            case EACCES, EPERM, EROFS:
                return .permissionOrReadOnly
            case ENOSPC, EDQUOT, EIO:
                return .diskFullOrIO
            case EBUSY, EAGAIN, EDEADLK:
                return .busyOrLocked
            default:
                break
            }
        }

        return .unknown
    }

    // MARK: - Initialization & Corrupt Database Recovery

    /// Opens and migrates the database at `databaseURL`, verifying WAL mode, foreign keys,
    /// and SQLite integrity before returning. Throws on corruption or migration failure.
    public init(
        databaseURL: URL,
        migrator: DatabaseMigrator? = nil,
        busyTimeoutMs: Int = 5_000,
        fileManager: FileManager = .default
    ) throws {
        let activeMigrator = migrator ?? Self.makeMigrator()
        let pool = try Self.openValidatedPool(
            at: databaseURL,
            migrator: activeMigrator,
            busyTimeoutMs: busyTimeoutMs,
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

    /// Opens the database at `databaseURL`, or—ONLY when `.confirmedCorruption` is detected on an
    /// existing file—preserves the original corrupt file (plus any `-wal`/`-shm` sidecars) with
    /// verified integrity at a timestamped backup path and initializes a clean replacement.
    ///
    /// Non-corruption failures (`.busyOrLocked`, `.permissionOrReadOnly`, `.diskFullOrIO`,
    /// `.migrationOrSchemaFailure`) NEVER move or modify the database file and are rethrown.
    public static func openOrRecover(
        at databaseURL: URL,
        preferTemporaryFallback: Bool = false,
        busyTimeoutMs: Int = 5_000,
        fileManager: FileManager = .default
    ) throws -> BrowserDatabase {
        let migrator = makeMigrator()
        do {
            let pool = try openValidatedPool(
                at: databaseURL,
                migrator: migrator,
                busyTimeoutMs: busyTimeoutMs,
                fileManager: fileManager
            )
            return BrowserDatabase(
                databaseURL: databaseURL,
                dbPool: pool,
                recoveryNotice: nil
            )
        } catch let openError {
            let failureKind = classifyOpenFailure(openError)
            guard failureKind == .confirmedCorruption,
                  fileManager.fileExists(atPath: databaseURL.path)
            else {
                if let dbError = openError as? BrowserDatabaseError {
                    throw dbError
                }
                throw BrowserDatabaseError.openFailure(
                    kind: failureKind,
                    message: openError.localizedDescription
                )
            }

            let backupURL = try preserveCorruptDatabase(at: databaseURL, fileManager: fileManager)

            if !preferTemporaryFallback {
                do {
                    let recoveredPool = try openValidatedPool(
                        at: databaseURL,
                        migrator: migrator,
                        busyTimeoutMs: busyTimeoutMs,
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
                busyTimeoutMs: busyTimeoutMs,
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

    private static func makeConfiguration(busyTimeoutMs: Int = 5_000) -> Configuration {
        let clampedMs = max(50, busyTimeoutMs)
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.label = "local.sequoia.browser.sqlite"
        config.busyMode = .timeout(Double(clampedMs) / 1_000.0)
        // Privacy: never leak statement arguments (URLs, titles, queries) in error descriptions.
        config.publicStatementArguments = false
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try db.execute(sql: "PRAGMA busy_timeout = \(clampedMs)")
        }
        return config
    }

    /// Builds the full production `DatabaseMigrator` (`v1_initial_schema`, `v2_fts_backfill`,
    /// `v3_saved_tabs_is_pinned`, `v4_phase4_site_exceptions`) with optional additional migrations
    /// (used in tests for rollback verification).
    public static func makeMigrator(
        extraMigrations: [(String, @Sendable (Database) throws -> Void)] = []
    ) -> DatabaseMigrator {
        var migrator = makeSchemaOnlyMigrator()

        migrator.registerMigration("v2_fts_backfill", foreignKeyChecks: .immediate) { db in
            try Self.rebuildFTSIndexesInTransaction(db)
        }

        // A14: Preserve local pinned tabs (`isPinned == true, pinId == nil`) as well as shared pins.
        migrator.registerMigration("v3_saved_tabs_is_pinned", foreignKeyChecks: .immediate) { db in
            try db.execute(sql: """
                ALTER TABLE saved_tabs
                ADD COLUMN isPinned INTEGER NOT NULL DEFAULT 0
                """)
            try db.execute(sql: """
                UPDATE saved_tabs
                SET isPinned = 1
                WHERE pinId IS NOT NULL
                """)
        }

        // Phase 4: Per-Space content blocker site protection exceptions.
        migrator.registerMigration("v4_phase4_site_exceptions", foreignKeyChecks: .immediate) { db in
            try db.execute(sql: """
                CREATE TABLE site_exceptions (
                    spaceId TEXT NOT NULL REFERENCES spaces(id) ON DELETE CASCADE,
                    host TEXT NOT NULL,
                    isProtectionDisabled INTEGER NOT NULL DEFAULT 1,
                    updatedAt REAL NOT NULL,
                    PRIMARY KEY (spaceId, host)
                )
                """)
            try db.execute(sql: """
                CREATE INDEX idx_site_exceptions_space
                ON site_exceptions(spaceId)
                """)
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
    ///
    /// Permission and I/O errors during inspection are classified accurately (NEVER as corruption).
    private static func validateSQLiteHeadersIfPresent(
        at databaseURL: URL,
        fileManager: FileManager
    ) throws {
        if fileManager.fileExists(atPath: databaseURL.path) {
            let fileSize: Int64
            let header: Data
            do {
                let attributes = try fileManager.attributesOfItem(atPath: databaseURL.path)
                fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                if fileSize > 0 {
                    let handle = try FileHandle(forReadingFrom: databaseURL)
                    defer { try? handle.close() }
                    header = try handle.read(upToCount: 16) ?? Data()
                } else {
                    header = Data()
                }
            } catch {
                let kind = classifyOpenFailure(error)
                let resolvedKind: DatabaseFailureKind = (kind == .unknown || kind == .confirmedCorruption)
                    ? .diskFullOrIO
                    : kind
                throw BrowserDatabaseError.openFailure(
                    kind: resolvedKind,
                    message: "Unable to read database file: \(error.localizedDescription)"
                )
            }

            if fileSize > 0 {
                guard fileSize >= 100 else {
                    throw BrowserDatabaseError.corruptDatabase("Truncated SQLite database header")
                }
                guard header == sqlite3HeaderMagic else {
                    throw BrowserDatabaseError.corruptDatabase("Invalid SQLite database header")
                }
            }
        }

        let walURL = URL(fileURLWithPath: databaseURL.path + "-wal")
        if fileManager.fileExists(atPath: walURL.path) {
            let walSize: Int64
            let walMagic: Data
            do {
                let walAttributes = try fileManager.attributesOfItem(atPath: walURL.path)
                walSize = (walAttributes[.size] as? NSNumber)?.int64Value ?? 0
                if walSize > 0 {
                    let walHandle = try FileHandle(forReadingFrom: walURL)
                    defer { try? walHandle.close() }
                    walMagic = try walHandle.read(upToCount: 4) ?? Data()
                } else {
                    walMagic = Data()
                }
            } catch {
                let kind = classifyOpenFailure(error)
                let resolvedKind: DatabaseFailureKind = (kind == .unknown || kind == .confirmedCorruption)
                    ? .diskFullOrIO
                    : kind
                throw BrowserDatabaseError.openFailure(
                    kind: resolvedKind,
                    message: "Unable to read SQLite WAL sidecar: \(error.localizedDescription)"
                )
            }

            // A 0-byte WAL file is valid in SQLite; only non-empty WAL files with invalid headers are corrupt.
            if walSize > 0 {
                guard walSize >= 32 else {
                    throw BrowserDatabaseError.corruptDatabase("Truncated SQLite WAL sidecar")
                }
                guard walMagic == sqliteWALHeaderMagicLE || walMagic == sqliteWALHeaderMagicBE else {
                    throw BrowserDatabaseError.corruptDatabase("Invalid SQLite WAL sidecar header")
                }
            }
        }
    }

    private static func openValidatedPool(
        at databaseURL: URL,
        migrator: DatabaseMigrator,
        busyTimeoutMs: Int,
        fileManager: FileManager
    ) throws -> DatabasePool {
        let parentDirectory = databaseURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)

        // Validate headers read-only before SQLite opens or touches `.sqlite` / `-wal` / `-shm`.
        try validateSQLiteHeadersIfPresent(at: databaseURL, fileManager: fileManager)

        let pool = try DatabasePool(
            path: databaseURL.path,
            configuration: makeConfiguration(busyTimeoutMs: busyTimeoutMs)
        )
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

    /// Backs up the corrupt database and all present sidecars (`-wal`, `-shm`) with exact byte-count
    /// and SHA-256 verification on copy fallback, rolling back all moves if any sidecar backup fails (A02).
    internal static func preserveCorruptDatabase(
        at databaseURL: URL,
        fileManager: FileManager = .default,
        onBeforeSidecarBackup: (@Sendable (String) throws -> Void)? = nil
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

        var itemsToBackup: [(source: URL, destination: URL, sidecarSuffix: String?)] = [
            (databaseURL, destinationURL, nil),
        ]
        for sidecarSuffix in ["-wal", "-shm"] {
            let sourceSidecar = URL(fileURLWithPath: databaseURL.path + sidecarSuffix)
            if fileManager.fileExists(atPath: sourceSidecar.path) {
                let backupSidecar = URL(fileURLWithPath: destinationURL.path + sidecarSuffix)
                itemsToBackup.append((sourceSidecar, backupSidecar, sidecarSuffix))
            }
        }

        var completedMoves: [(source: URL, destination: URL)] = []
        do {
            for item in itemsToBackup {
                if let sidecarSuffix = item.sidecarSuffix {
                    try onBeforeSidecarBackup?(sidecarSuffix)
                }
                try moveOrVerifiedCopy(
                    from: item.source,
                    to: item.destination,
                    fileManager: fileManager
                )
                completedMoves.append((source: item.source, destination: item.destination))
            }
        } catch {
            // Rollback any already-moved files in reverse order so the original DB + sidecars remain intact.
            for moved in completedMoves.reversed() {
                try? moveOrVerifiedCopy(
                    from: moved.destination,
                    to: moved.source,
                    fileManager: fileManager
                )
            }
            throw BrowserDatabaseError.corruptBackupFailed(
                "Backup aborted and original files restored: \(error.localizedDescription)"
            )
        }

        return destinationURL
    }

    private static func moveOrVerifiedCopy(
        from sourceURL: URL,
        to destinationURL: URL,
        fileManager: FileManager
    ) throws {
        do {
            try fileManager.moveItem(at: sourceURL, to: destinationURL)
        } catch {
            // Copy fallback: verify exact byte length AND SHA-256 digest before removing original.
            let (sourceSize, sourceDigest) = try sha256AndByteCount(of: sourceURL)
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
            let (destinationSize, destinationDigest) = try sha256AndByteCount(of: destinationURL)

            guard sourceSize == destinationSize, sourceDigest == destinationDigest else {
                try? fileManager.removeItem(at: destinationURL)
                throw BrowserDatabaseError.corruptBackupFailed(
                    "SHA-256 integrity mismatch during backup copy"
                )
            }

            try fileManager.removeItem(at: sourceURL)
        }
    }

    internal static func sha256AndByteCount(of fileURL: URL) throws -> (Int64, SHA256.Digest) {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        var totalBytes: Int64 = 0
        let chunkSize = 64 * 1024

        while true {
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                break
            }
            totalBytes += Int64(chunk.count)
            hasher.update(data: chunk)
        }

        return (totalBytes, hasher.finalize())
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
                SELECT id, spaceId, pinId, isPinned, title, url, sortOrder, lastActiveAt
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
                let isPinnedInt: Int = row["isPinned"]
                let url: String? = row["url"]
                let lastActiveTimestamp: Double = row["lastActiveAt"]
                return SavedTabRecord(
                    id: id,
                    spaceID: spaceID,
                    pinID: pinID,
                    isPinned: (isPinnedInt != 0) || (pinID != nil),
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

            // 2. Filter, sanitize, clean obsolete global_pins, and upsert valid pins.
            var seenPinURLs = Set<String>()
            var validPins: [GlobalPin] = []
            for pin in snapshot.globalPins {
                guard let parsedURL = URL(string: pin.url),
                      PrivacyBoundary.isEligibleForSharedPin(url: parsedURL)
                else {
                    continue
                }
                guard seenPinURLs.insert(pin.url).inserted else {
                    continue
                }
                let sanitizedPin = GlobalPin(
                    id: pin.id,
                    url: pin.url,
                    title: PrivacyBoundary.sanitizedTitle(pin.title, fallbackURL: parsedURL),
                    sortOrder: pin.sortOrder
                )
                validPins.append(sanitizedPin)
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

            // Prepare validated tabs (keeping stable IDs, valid Space refs, isPinned, and unique (spaceId, pinId)).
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

                // A06/A45: Never persist auth-secret callback URLs or non-HTTP(S) URLs to disk.
                let safeURL: String?
                if let rawURL = tab.url {
                    let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    safeURL = PrivacyBoundary.isEligibleForPersistence(urlString: trimmed) ? trimmed : nil
                } else {
                    safeURL = nil
                }

                let sanitizedTabTitle: String
                if safeURL == nil && tab.url == nil {
                    sanitizedTabTitle = PrivacyBoundary.isSensitiveAuthTitle(tab.title)
                        ? "Start Page"
                        : (tab.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Start Page" : tab.title)
                } else if safeURL == nil {
                    // Tab URL was stripped for privacy (auth secret); do not persist sensitive title either.
                    sanitizedTabTitle = "Start Page"
                } else {
                    sanitizedTabTitle = PrivacyBoundary.sanitizedTitle(
                        tab.title,
                        fallbackURL: safeURL.flatMap(URL.init(string:))
                    )
                }

                tabsToPersist.append(
                    SavedTabRecord(
                        id: tab.id,
                        spaceID: tab.spaceID,
                        pinID: resolvedPinID,
                        isPinned: tab.isPinned || (resolvedPinID != nil),
                        title: sanitizedTabTitle,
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
                    INSERT INTO saved_tabs(id, spaceId, pinId, isPinned, title, url, sortOrder, lastActiveAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        spaceId = excluded.spaceId,
                        pinId = excluded.pinId,
                        isPinned = excluded.isPinned,
                        title = excluded.title,
                        url = excluded.url,
                        sortOrder = excluded.sortOrder,
                        lastActiveAt = excluded.lastActiveAt
                    """,
                    arguments: [
                        tab.id.uuidString,
                        tab.spaceID.uuidString,
                        tab.pinID?.uuidString,
                        tab.isPinned ? 1 : 0,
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

            // 6. A77: Prune any stale empty spaces not in an explicit snapshot (e.g. default
            // production seed rows left unused when hosted tests save disposable Space UUIDs).
            if !snapshot.spaces.isEmpty {
                let persistedSpaceIDStrings = Set(persistedSpaceIDs.map(\.uuidString))
                let existingSpaceIDs = try String.fetchAll(db, sql: "SELECT id FROM spaces")
                for existingID in existingSpaceIDs where !persistedSpaceIDStrings.contains(existingID) {
                    let hasSavedTabs = (try Int.fetchOne(
                        db,
                        sql: "SELECT 1 FROM saved_tabs WHERE spaceId = ? LIMIT 1",
                        arguments: [existingID]
                    )) != nil
                    let hasBookmarks = (try Int.fetchOne(
                        db,
                        sql: "SELECT 1 FROM bookmarks WHERE spaceId = ? LIMIT 1",
                        arguments: [existingID]
                    )) != nil
                    let hasHistory = (try Int.fetchOne(
                        db,
                        sql: "SELECT 1 FROM history_entries WHERE spaceId = ? LIMIT 1",
                        arguments: [existingID]
                    )) != nil
                    let hasDownloads = (try Int.fetchOne(
                        db,
                        sql: "SELECT 1 FROM downloads WHERE spaceId = ? LIMIT 1",
                        arguments: [existingID]
                    )) != nil
                    let hasSiteExceptions = (try Int.fetchOne(
                        db,
                        sql: "SELECT 1 FROM site_exceptions WHERE spaceId = ? LIMIT 1",
                        arguments: [existingID]
                    )) != nil

                    if !hasSavedTabs && !hasBookmarks && !hasHistory && !hasDownloads && !hasSiteExceptions {
                        try db.execute(
                            sql: "DELETE FROM spaces WHERE id = ?",
                            arguments: [existingID]
                        )
                    }
                }
            }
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

        let effectiveTitle = PrivacyBoundary.sanitizedTitle(
            title,
            fallbackURL: URL(string: trimmedURL)
        )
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

    /// Updates ONLY the title of an existing history entry (and refreshes `history_fts`)
    /// without incrementing `visitCount` (A11).
    public func updateHistoryTitle(
        spaceID: UUID,
        url: String,
        title: String
    ) async throws {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PrivacyBoundary.isEligibleForPersistence(urlString: trimmedURL) else {
            return
        }

        let sanitizedTitle = PrivacyBoundary.sanitizedTitle(
            title,
            fallbackURL: URL(string: trimmedURL)
        )

        try await dbPool.write { db in
            guard let existingID = try Int64.fetchOne(
                db,
                sql: "SELECT id FROM history_entries WHERE spaceId = ? AND url = ?",
                arguments: [spaceID.uuidString, trimmedURL]
            ) else {
                return
            }

            try db.execute(
                sql: "UPDATE history_entries SET title = ? WHERE id = ?",
                arguments: [sanitizedTitle, existingID]
            )
            try db.execute(
                sql: "DELETE FROM history_fts WHERE rowid = ?",
                arguments: [existingID]
            )
            try db.execute(
                sql: "INSERT INTO history_fts(rowid, title, url) VALUES (?, ?, ?)",
                arguments: [existingID, sanitizedTitle, trimmedURL]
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
        guard PrivacyBoundary.isEligibleForPersistence(urlString: trimmedURL) else {
            throw StorageRuntimeError.rejectedByPrivacyPolicy(
                URLRejectionReason.authSecretNotPersistable.userMessage
            )
        }

        let effectiveTitle = PrivacyBoundary.sanitizedTitle(
            bookmark.title,
            fallbackURL: URL(string: trimmedURL)
        )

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
                    WHERE id = ? AND spaceId = ?
                    """,
                    arguments: [
                        effectiveTitle,
                        bookmark.isStartFavorite ? 1 : 0,
                        bookmark.sortOrder,
                        existingID,
                        bookmark.spaceID.uuidString,
                    ]
                )
                rowID = existingID
            } else if let explicitID = bookmark.id,
                      try Int64.fetchOne(
                          db,
                          sql: "SELECT id FROM bookmarks WHERE id = ? AND spaceId = ?",
                          arguments: [explicitID, bookmark.spaceID.uuidString]
                      ) != nil
            {
                // A17/A53: Strictly scope updates by BOTH id AND spaceId.
                try db.execute(
                    sql: """
                    UPDATE bookmarks
                    SET title = ?, url = ?, isStartFavorite = ?, sortOrder = ?
                    WHERE id = ? AND spaceId = ?
                    """,
                    arguments: [
                        effectiveTitle,
                        trimmedURL,
                        bookmark.isStartFavorite ? 1 : 0,
                        bookmark.sortOrder,
                        explicitID,
                        bookmark.spaceID.uuidString,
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

    /// Deletes a bookmark only if it belongs to `spaceID`, removing its `bookmark_fts` row first (A17/A53).
    public func deleteBookmark(id: Int64, spaceID: UUID) async throws {
        try await dbPool.write { db in
            // Always delete FTS row BEFORE deleting the source row, strictly scoped to spaceId.
            try db.execute(
                sql: """
                DELETE FROM bookmark_fts
                WHERE rowid IN (SELECT id FROM bookmarks WHERE id = ? AND spaceId = ?)
                """,
                arguments: [id, spaceID.uuidString]
            )
            try db.execute(
                sql: "DELETE FROM bookmarks WHERE id = ? AND spaceId = ?",
                arguments: [id, spaceID.uuidString]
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
                guard PrivacyBoundary.isEligibleForPersistence(urlString: trimmedURL),
                      seenURLs.insert(trimmedURL).inserted
                else {
                    continue
                }

                let effectiveTitle = PrivacyBoundary.sanitizedTitle(
                    slot.title,
                    fallbackURL: URL(string: trimmedURL)
                )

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
                        WHERE id = ? AND spaceId = ?
                        """,
                        arguments: [effectiveTitle, slot.slotIndex, existingID, spaceID.uuidString]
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
        let safeOrigin: String?
        if let rawOrigin = download.sourceOrigin {
            safeOrigin = PrivacyBoundary.sanitizedDownloadOrigin(from: URL(string: rawOrigin))
        } else {
            safeOrigin = nil
        }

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
                    safeOrigin,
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

    // MARK: - Scoped Privacy Clearing & Space Deletion (A05 — FTS Deleted First)

    public func clearSpaceData(spaceID: UUID, scope: DataClearingScope) async throws {
        try await dbPool.write { db in
            if scope.clearHistory {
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

            if scope.clearDownloads {
                try db.execute(
                    sql: "DELETE FROM downloads WHERE spaceId = ?",
                    arguments: [spaceID.uuidString]
                )
            }

            if scope.clearBookmarksAndFavorites {
                // Delete FTS index rows BEFORE deleting source bookmarks rows.
                try db.execute(
                    sql: """
                    DELETE FROM bookmark_fts
                    WHERE rowid IN (SELECT id FROM bookmarks WHERE spaceId = ?)
                    """,
                    arguments: [spaceID.uuidString]
                )
                try db.execute(
                    sql: "DELETE FROM bookmarks WHERE spaceId = ?",
                    arguments: [spaceID.uuidString]
                )
            }

            if scope.clearSavedTabsAndPins {
                try db.execute(
                    sql: "DELETE FROM selected_tabs WHERE spaceId = ?",
                    arguments: [spaceID.uuidString]
                )
                try db.execute(
                    sql: "DELETE FROM saved_tabs WHERE spaceId = ?",
                    arguments: [spaceID.uuidString]
                )
            }

            if scope.clearSiteExceptions {
                try db.execute(
                    sql: "DELETE FROM site_exceptions WHERE spaceId = ?",
                    arguments: [spaceID.uuidString]
                )
            }
        }
    }

    public func clearAllNormalData(scope: DataClearingScope) async throws {
        try await dbPool.write { db in
            if scope.clearHistory {
                try db.execute(sql: "DELETE FROM history_fts")
                try db.execute(sql: "DELETE FROM history_entries")
            }

            if scope.clearDownloads {
                try db.execute(sql: "DELETE FROM downloads")
            }

            if scope.clearBookmarksAndFavorites {
                try db.execute(sql: "DELETE FROM bookmark_fts")
                try db.execute(sql: "DELETE FROM bookmarks")
            }

            if scope.clearSavedTabsAndPins {
                try db.execute(sql: "DELETE FROM selected_tabs")
                try db.execute(sql: "DELETE FROM saved_tabs")
                try db.execute(sql: "DELETE FROM global_pins")
                try db.execute(sql: "DELETE FROM session_state")
            }

            if scope.clearSiteExceptions {
                try db.execute(sql: "DELETE FROM site_exceptions")
            }
        }
    }

    // MARK: - Site Protection Exceptions & Space Lifecycle (Phase 4)

    public func upsertSiteException(_ exception: SiteProtectionException) async throws {
        guard let normalizedHost = SiteProtectionException.normalizeHost(exception.host) else {
            throw BrowserDatabaseError.invalidRecord("Site protection exception host cannot be empty or invalid.")
        }

        try await dbPool.write { db in
            try db.execute(
                sql: """
                INSERT INTO site_exceptions(spaceId, host, isProtectionDisabled, updatedAt)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(spaceId, host) DO UPDATE SET
                    isProtectionDisabled = excluded.isProtectionDisabled,
                    updatedAt = excluded.updatedAt
                """,
                arguments: [
                    exception.spaceID.uuidString,
                    normalizedHost,
                    exception.isProtectionDisabled ? 1 : 0,
                    exception.updatedAt.timeIntervalSince1970,
                ]
            )
        }
    }

    public func deleteSiteException(spaceID: UUID, host: String) async throws {
        guard let normalizedHost = SiteProtectionException.normalizeHost(host) else {
            return
        }

        try await dbPool.write { db in
            try db.execute(
                sql: "DELETE FROM site_exceptions WHERE spaceId = ? AND host = ?",
                arguments: [spaceID.uuidString, normalizedHost]
            )
        }
    }

    public func listSiteExceptions(spaceID: UUID) async throws -> [SiteProtectionException] {
        try await dbPool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT spaceId, host, isProtectionDisabled, updatedAt
                FROM site_exceptions
                WHERE spaceId = ?
                ORDER BY host ASC
                """,
                arguments: [spaceID.uuidString]
            )
            return rows.compactMap { row in
                let spaceIDString: String? = row["spaceId"]
                let host: String? = row["host"]
                guard let spaceIDString,
                      let decodedSpaceID = UUID(uuidString: spaceIDString),
                      let host,
                      let normalizedHost = SiteProtectionException.normalizeHost(host)
                else {
                    return nil
                }
                let disabledInt: Int = row["isProtectionDisabled"]
                let updatedTimestamp: Double = row["updatedAt"]
                return SiteProtectionException(
                    spaceID: decodedSpaceID,
                    host: normalizedHost,
                    isProtectionDisabled: disabledInt != 0,
                    updatedAt: Date(timeIntervalSince1970: updatedTimestamp)
                )
            }
        }
    }

    public func upsertSpace(_ space: BrowserSpace) async throws {
        let trimmedName = space.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw BrowserDatabaseError.invalidRecord("Space name cannot be empty.")
        }

        try await dbPool.write { db in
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
                    trimmedName,
                    space.dotColorHexDark,
                    space.dotColorHexLight,
                    space.sortOrder,
                ]
            )
        }
    }

    /// Atomically deletes a Space while enforcing that at least one Space remains, cleaning up
    /// FTS5 rows BEFORE cascading base deletes, migrating `session_state.activeSpaceId` to
    /// `fallbackActiveSpaceID` when needed, and leaving `global_pins` and other Spaces intact.
    public func deleteSpace(spaceID: UUID, fallbackActiveSpaceID: UUID) async throws {
        try await dbPool.write { db in
            let spaceCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM spaces") ?? 0
            guard spaceCount > 1 else {
                throw BrowserDatabaseError.invalidRecord("Cannot delete the last remaining Space.")
            }

            guard spaceID != fallbackActiveSpaceID else {
                throw BrowserDatabaseError.invalidRecord("Fallback active Space cannot match the Space being deleted.")
            }

            let fallbackExists = (try Int.fetchOne(
                db,
                sql: "SELECT 1 FROM spaces WHERE id = ? LIMIT 1",
                arguments: [fallbackActiveSpaceID.uuidString]
            )) != nil
            guard fallbackExists else {
                throw BrowserDatabaseError.invalidRecord("Fallback active Space does not exist.")
            }

            // Delete FTS5 rows BEFORE deleting/cascading base rows.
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

            // Re-point session_state BEFORE deleting the Space row so ON DELETE CASCADE never wipes session_state.
            try db.execute(
                sql: """
                UPDATE session_state
                SET activeSpaceId = ?
                WHERE singleton = 1 AND activeSpaceId = ?
                """,
                arguments: [fallbackActiveSpaceID.uuidString, spaceID.uuidString]
            )

            // Deleting the Space cascades saved_tabs, selected_tabs, history_entries, bookmarks,
            // downloads, and site_exceptions while preserving global_pins for surviving Spaces.
            try db.execute(
                sql: "DELETE FROM spaces WHERE id = ?",
                arguments: [spaceID.uuidString]
            )
        }
    }

    public func spaceDataCounts(
        spaceID: UUID
    ) async throws -> (bookmarkCount: Int, historyCount: Int, downloadCount: Int, exceptionCount: Int) {
        try await dbPool.read { db in
            let spaceIDString = spaceID.uuidString
            let bookmarkCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM bookmarks WHERE spaceId = ?",
                arguments: [spaceIDString]
            ) ?? 0
            let historyCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM history_entries WHERE spaceId = ?",
                arguments: [spaceIDString]
            ) ?? 0
            let downloadCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM downloads WHERE spaceId = ?",
                arguments: [spaceIDString]
            ) ?? 0
            let exceptionCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM site_exceptions WHERE spaceId = ?",
                arguments: [spaceIDString]
            ) ?? 0
            return (
                bookmarkCount: bookmarkCount,
                historyCount: historyCount,
                downloadCount: downloadCount,
                exceptionCount: exceptionCount
            )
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

    /// Executes a raw read block (intended for targeted benchmark/verification tests).
    internal func executeTestRead<T: Sendable>(_ value: @Sendable @escaping (Database) throws -> T) async throws -> T {
        try await dbPool.read(value)
    }

    /// Executes a raw write block inside a transaction (intended for targeted migration/backfill tests).
    internal func executeTestWrite(_ updates: @Sendable @escaping (Database) throws -> Void) async throws {
        try await dbPool.write(updates)
    }

    /// Idempotently closes all writer and reader SQLite connections in the GRDB pool (A67).
    public func close() throws {
        guard !isClosed else { return }
        try dbPool.close()
        isClosed = true
    }

    public func closeStorage() async throws {
        try close()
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
