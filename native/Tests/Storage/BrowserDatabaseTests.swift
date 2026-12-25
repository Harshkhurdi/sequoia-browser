import Foundation
import GRDB
import os
import XCTest
@testable import SequoiaBrowser

final class BrowserDatabaseTests: XCTestCase {
    private var tempRootURL: URL!
    private var activePreferencesStores: [PreferencesStore] = []
    private var trackedDatabases: [BrowserDatabase] = []
    private var trackedManagedStorages: [ManagedBrowserStorage] = []
    private var trackedExtraTempDirectories: [URL] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        let uniqueDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SequoiaStorageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: uniqueDir, withIntermediateDirectories: true)
        tempRootURL = uniqueDir
        activePreferencesStores = []
        trackedDatabases = []
        trackedManagedStorages = []
        trackedExtraTempDirectories = []
    }

    override func tearDown() async throws {
        // A67/A76: Close EVERY ManagedBrowserStorage and BrowserDatabase BEFORE removing directories
        // so SQLite never logs `vnode unlinked while in use`.
        for storage in trackedManagedStorages {
            try? await storage.closeStorage()
        }
        trackedManagedStorages = []

        for db in trackedDatabases {
            try? await db.closeStorage()
        }
        trackedDatabases = []

        for store in activePreferencesStores {
            store.removeIsolatedSuite()
        }
        activePreferencesStores = []

        for extraDir in trackedExtraTempDirectories {
            if FileManager.default.fileExists(atPath: extraDir.path) {
                try? FileManager.default.removeItem(at: extraDir)
            }
        }
        trackedExtraTempDirectories = []

        if let tempRootURL, FileManager.default.fileExists(atPath: tempRootURL.path) {
            try? FileManager.default.removeItem(at: tempRootURL)
        }
        tempRootURL = nil
        try await super.tearDown()
    }

    @discardableResult
    private func track(_ db: BrowserDatabase) -> BrowserDatabase {
        trackedDatabases.append(db)
        return db
    }

    @discardableResult
    private func track(_ storage: ManagedBrowserStorage) -> ManagedBrowserStorage {
        trackedManagedStorages.append(storage)
        return storage
    }

    private func makeDatabaseURL(name: String = "sequoia.sqlite") -> URL {
        tempRootURL.appendingPathComponent(name, isDirectory: false)
    }

    // MARK: - 1. WAL Mode & Foreign Keys

    func testWALModeAndForeignKeysEnabledOnReadAndWriteConnections() async throws {
        let dbURL = makeDatabaseURL()
        let db = track(try BrowserDatabase(databaseURL: dbURL))

        let journalMode = try await db.journalMode()
        XCTAssertEqual(journalMode.lowercased(), "wal", "DatabasePool must run in WAL mode")

        let readerFK = try await db.readConnectionForeignKeysEnabled()
        let writerFK = try await db.writeConnectionForeignKeysEnabled()
        let bothFK = try await db.foreignKeysEnabled()
        XCTAssertTrue(readerFK, "PRAGMA foreign_keys must be ON for reader connections")
        XCTAssertTrue(writerFK, "PRAGMA foreign_keys must be ON for writer connections")
        XCTAssertTrue(bothFK)

        // Verify foreign key enforcement actually rejects an orphan Space reference.
        let unknownSpaceID = UUID()
        do {
            try await db.recordHistoryVisit(
                spaceID: unknownSpaceID,
                url: "https://example.org/orphan",
                title: "Orphan Visit",
                visitedAt: Date()
            )
            XCTFail("Expected foreign key constraint failure for unknown spaceId")
        } catch {
            // Expected SQLite foreign key violation.
        }
        try await db.close()
    }

    // MARK: - 2. Migration Backfill & Rollback on Simulated Failure

    func testMigrationBackfillAndSimulatedFailureRollback() async throws {
        let dbURL = makeDatabaseURL(name: "migration.sqlite")
        let spaceID = BrowserSpace.engineeringID

        // Step A: Open with schema-only v1 migration and insert unindexed base rows directly.
        let db = track(try BrowserDatabase(
            databaseURL: dbURL,
            migrator: BrowserDatabase.makeSchemaOnlyMigrator()
        ))

        try await db.executeTestWrite { rawDB in
            try rawDB.execute(
                sql: """
                INSERT INTO history_entries(spaceId, url, title, visitCount, lastVisitedAt)
                VALUES (?, ?, ?, 1, ?)
                """,
                arguments: [spaceID.uuidString, "https://example.org/backfill-history", "Backfill History Entry", 1_700_000_000.0]
            )
            try rawDB.execute(
                sql: """
                INSERT INTO bookmarks(spaceId, title, url, isStartFavorite, sortOrder, createdAt)
                VALUES (?, ?, ?, 0, 0, ?)
                """,
                arguments: [spaceID.uuidString, "Backfill Bookmark Entry", "https://example.org/backfill-bookmark", 1_700_000_000.0]
            )
        }

        let beforeCounts = try await db.ftsRowCounts()
        XCTAssertEqual(beforeCounts.history, 0)
        XCTAssertEqual(beforeCounts.bookmarks, 0)

        // Step B: Run v2_fts_backfill and verify both FTS5 indexes are rebuilt transactionally.
        try await db.applyMigrations(BrowserDatabase.makeMigrator())

        let afterBackfillCounts = try await db.ftsRowCounts()
        XCTAssertEqual(afterBackfillCounts.history, 1)
        XCTAssertEqual(afterBackfillCounts.bookmarks, 1)

        let backfilledHistory = try await db.searchHistory(spaceID: spaceID, query: "Backfill", limit: 10)
        XCTAssertEqual(backfilledHistory.count, 1)
        XCTAssertEqual(backfilledHistory.first?.url, "https://example.org/backfill-history")

        let backfilledBookmarks = try await db.searchBookmarks(spaceID: spaceID, query: "Backfill", limit: 10)
        XCTAssertEqual(backfilledBookmarks.count, 1)
        XCTAssertEqual(backfilledBookmarks.first?.url, "https://example.org/backfill-bookmark")

        // Step C: Simulate a failing v3 migration and prove GRDB rolls back cleanly.
        struct SimulatedMigrationFailure: Error {}
        let failingMigrator = BrowserDatabase.makeMigrator(extraMigrations: [
            ("v3_simulated_failure", { rawDB in
                try rawDB.execute(
                    sql: """
                    INSERT INTO spaces(id, name, dotColorHexDark, dotColorHexLight, sortOrder)
                    VALUES (?, 'ShouldRollback', '#FFFFFF', '#000000', 99)
                    """,
                    arguments: [UUID().uuidString]
                )
                try rawDB.execute(sql: "DELETE FROM history_entries")
                throw SimulatedMigrationFailure()
            }),
        ])

        do {
            try await db.applyMigrations(failingMigrator)
            XCTFail("Expected simulated failing migration to throw")
        } catch is SimulatedMigrationFailure {
            // Expected failure.
        }

        // Verify prior data is completely intact and partial writes were rolled back.
        let historyAfterRollback = try await db.listRecentHistory(spaceID: spaceID, limit: 10)
        XCTAssertEqual(historyAfterRollback.count, 1, "Failed migration must roll back DELETE")
        XCTAssertEqual(historyAfterRollback.first?.title, "Backfill History Entry")

        let ftsAfterRollback = try await db.ftsRowCounts()
        XCTAssertEqual(ftsAfterRollback.history, 1)
        XCTAssertEqual(ftsAfterRollback.bookmarks, 1)
        try await db.close()
    }

    // MARK: - 3. Transactional FTS5 Consistency (INSERT, UPDATE, DELETE, Clear, Space Delete)

    func testTransactionalFTSConsistencyAcrossInsertUpdateDeleteAndClear() async throws {
        let db = track(try BrowserDatabase(databaseURL: makeDatabaseURL()))

        let engID = BrowserSpace.engineeringID

        // INSERT history
        try await db.recordHistoryVisit(
            spaceID: engID,
            url: "https://swift.org/documentation",
            title: "Original Alpha Title",
            visitedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        var counts = try await db.ftsRowCounts()
        XCTAssertEqual(counts.history, 1)
        let originalHistory = try await db.searchHistory(spaceID: engID, query: "Original", limit: 10)
        XCTAssertEqual(originalHistory.count, 1)

        // UPDATE same URL with new title -> old title must disappear from FTS, new title must match
        try await db.recordHistoryVisit(
            spaceID: engID,
            url: "https://swift.org/documentation",
            title: "Updated Omega Title",
            visitedAt: Date(timeIntervalSince1970: 1_700_000_200)
        )
        counts = try await db.ftsRowCounts()
        XCTAssertEqual(counts.history, 1, "Updating history entry must not duplicate FTS rows")
        let staleOriginalHistory = try await db.searchHistory(spaceID: engID, query: "Original", limit: 10)
        XCTAssertTrue(
            staleOriginalHistory.isEmpty,
            "Stale FTS title token must be removed on UPDATE"
        )
        let updatedHistory = try await db.searchHistory(spaceID: engID, query: "Omega", limit: 10)
        XCTAssertEqual(updatedHistory.count, 1)
        XCTAssertEqual(updatedHistory.first?.visitCount, 2)

        // INSERT & UPDATE bookmark
        let insertedBookmark = try await db.upsertBookmark(
            BookmarkRecord(
                spaceID: engID,
                title: "Initial Quartz Bookmark",
                url: "https://example.org/quartz",
                isStartFavorite: false,
                sortOrder: 0
            )
        )
        let bookmarkID = try XCTUnwrap(insertedBookmark.id)
        counts = try await db.ftsRowCounts()
        XCTAssertEqual(counts.bookmarks, 1)

        let updatedBookmark = try await db.upsertBookmark(
            BookmarkRecord(
                id: bookmarkID,
                spaceID: engID,
                title: "Renamed Obsidian Bookmark",
                url: "https://example.org/quartz",
                isStartFavorite: true,
                sortOrder: 1
            )
        )
        XCTAssertEqual(updatedBookmark.id, bookmarkID)
        counts = try await db.ftsRowCounts()
        XCTAssertEqual(counts.bookmarks, 1)
        let staleInitialBookmarks = try await db.searchBookmarks(spaceID: engID, query: "Initial", limit: 10)
        let obsidianBookmarks = try await db.searchBookmarks(spaceID: engID, query: "Obsidian", limit: 10)
        let urlQuartzBookmarks = try await db.searchBookmarks(spaceID: engID, query: "quartz", limit: 10)
        XCTAssertTrue(staleInitialBookmarks.isEmpty, "Stale FTS title token must be removed on bookmark UPDATE")
        XCTAssertEqual(obsidianBookmarks.count, 1)
        XCTAssertEqual(urlQuartzBookmarks.count, 1, "URL column token must remain searchable after title UPDATE")

        // DELETE bookmark by id + spaceID -> zero stale FTS rows
        try await db.deleteBookmark(id: bookmarkID, spaceID: engID)
        counts = try await db.ftsRowCounts()
        XCTAssertEqual(counts.bookmarks, 0)
        let remainingObsidianBookmarks = try await db.searchBookmarks(spaceID: engID, query: "Obsidian", limit: 10)
        XCTAssertTrue(remainingObsidianBookmarks.isEmpty)

        // Clear space history -> zero stale history FTS rows
        try await db.clearSpaceData(spaceID: engID, clearHistory: true, clearDownloads: false)
        counts = try await db.ftsRowCounts()
        XCTAssertEqual(counts.history, 0)
        let remainingOmegaHistory = try await db.searchHistory(spaceID: engID, query: "Omega", limit: 10)
        XCTAssertTrue(remainingOmegaHistory.isEmpty)

        // Space deletion -> cleans FTS rows before cascading source rows
        let readingID = BrowserSpace.readingID
        try await db.recordHistoryVisit(
            spaceID: readingID,
            url: "https://reading.example.org/essay",
            title: "Reading Space Essay",
            visitedAt: Date()
        )
        _ = try await db.upsertBookmark(
            BookmarkRecord(
                spaceID: readingID,
                title: "Reading Space Bookmark",
                url: "https://reading.example.org/book"
            )
        )
        counts = try await db.ftsRowCounts()
        XCTAssertEqual(counts.history, 1)
        XCTAssertEqual(counts.bookmarks, 1)

        try await db.deleteSpace(id: readingID)
        counts = try await db.ftsRowCounts()
        XCTAssertEqual(counts.history, 0, "Deleting a Space must remove its history_fts rows")
        XCTAssertEqual(counts.bookmarks, 0, "Deleting a Space must remove its bookmark_fts rows")
        try await db.close()
    }

    // MARK: - 4. Bookmark-Only Terms Match Without History

    func testBookmarkOnlyTermsMatchWithoutHistoryVisits() async throws {
        let db = track(try BrowserDatabase(databaseURL: makeDatabaseURL()))

        let engID = BrowserSpace.engineeringID
        _ = try await db.upsertBookmark(
            BookmarkRecord(
                spaceID: engID,
                title: "Zirconium Reference Manual",
                url: "https://docs.example.org/zirconium"
            )
        )

        let bookmarkHits = try await db.searchBookmarks(spaceID: engID, query: "zircon", limit: 10)
        XCTAssertEqual(bookmarkHits.count, 1)
        XCTAssertEqual(bookmarkHits.first?.title, "Zirconium Reference Manual")

        let historyHits = try await db.searchHistory(spaceID: engID, query: "zircon", limit: 10)
        XCTAssertTrue(historyHits.isEmpty)
        try await db.close()
    }

    // MARK: - 5. Identical URLs Isolated Across Spaces (Filtered BEFORE Limit)

    func testIdenticalURLsIsolatedAcrossSpacesAndFilteredBeforeLimit() async throws {
        let db = track(try BrowserDatabase(databaseURL: makeDatabaseURL()))

        let spaceA = BrowserSpace.engineeringID
        let spaceB = BrowserSpace.designID
        let sharedURL = "https://example.org/shared-workspace"

        // Populate Space A with many matching items plus the shared URL.
        for index in 0..<25 {
            try await db.recordHistoryVisit(
                spaceID: spaceA,
                url: "https://example.org/shared-extra-\(index)",
                title: "Shared Nebula Doc \(index)",
                visitedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index))
            )
            _ = try await db.upsertBookmark(
                BookmarkRecord(
                    spaceID: spaceA,
                    title: "Shared Nebula Bookmark \(index)",
                    url: "https://example.org/shared-bm-\(index)"
                )
            )
        }
        try await db.recordHistoryVisit(
            spaceID: spaceA,
            url: sharedURL,
            title: "Space A Shared Nebula",
            visitedAt: Date(timeIntervalSince1970: 1_700_001_000)
        )
        _ = try await db.upsertBookmark(
            BookmarkRecord(
                spaceID: spaceA,
                title: "Space A Shared Nebula Bookmark",
                url: sharedURL
            )
        )

        // Populate Space B with the exact same URL but Space B's title.
        try await db.recordHistoryVisit(
            spaceID: spaceB,
            url: sharedURL,
            title: "Space B Shared Nebula",
            visitedAt: Date(timeIntervalSince1970: 1_700_000_001)
        )
        _ = try await db.upsertBookmark(
            BookmarkRecord(
                spaceID: spaceB,
                title: "Space B Shared Nebula Bookmark",
                url: sharedURL
            )
        )

        // With limit: 1 on Space B, Space filtering MUST happen BEFORE ordering/limiting!
        let historyB = try await db.searchHistory(spaceID: spaceB, query: "Shared Nebula", limit: 1)
        XCTAssertEqual(historyB.count, 1)
        XCTAssertEqual(historyB.first?.spaceID, spaceB)
        XCTAssertEqual(historyB.first?.title, "Space B Shared Nebula")

        let bookmarksB = try await db.searchBookmarks(spaceID: spaceB, query: "Shared Nebula", limit: 1)
        XCTAssertEqual(bookmarksB.count, 1)
        XCTAssertEqual(bookmarksB.first?.spaceID, spaceB)
        XCTAssertEqual(bookmarksB.first?.title, "Space B Shared Nebula Bookmark")

        // Ensure Space A results never contain Space B entries.
        let historyA = try await db.searchHistory(spaceID: spaceA, query: "Shared Nebula", limit: 50)
        XCTAssertTrue(historyA.allSatisfy { $0.spaceID == spaceA })
        XCTAssertFalse(historyA.contains { $0.title == "Space B Shared Nebula" })
        try await db.close()
    }

    // MARK: - 6. Safe FTS5 Query Builder (Quotes, URLs, Punctuation, Unicode)

    func testFTSQueryBuilderAndSearchHandleQuotesPunctuationURLsAndUnicode() async throws {
        // Direct builder unit assertions
        XCTAssertNil(FTSQueryBuilder.buildMatchExpression(for: ""))
        XCTAssertNil(FTSQueryBuilder.buildMatchExpression(for: "    \t\n "))
        XCTAssertNil(FTSQueryBuilder.buildMatchExpression(for: "???..."))
        XCTAssertNil(FTSQueryBuilder.buildMatchExpression(for: "\"???...\""))
        XCTAssertNil(FTSQueryBuilder.buildMatchExpression(for: "--- &&& \"\""))

        XCTAssertEqual(
            FTSQueryBuilder.buildMatchExpression(for: "foo \"bar\" baz"),
            "\"foo\"* \"\"\"bar\"\"\"* \"baz\"*"
        )
        XCTAssertEqual(
            FTSQueryBuilder.buildMatchExpression(for: "\"https://example.org/a?x=1\""),
            "\"\"\"https://example.org/a?x=1\"\"\"*"
        )
        XCTAssertEqual(
            FTSQueryBuilder.buildMatchExpression(for: "cafés 東京"),
            "\"cafés\"* \"東京\"*"
        )

        // Token count bound (max 12)
        let twentyTokens = (1...20).map { "word\($0)" }.joined(separator: " ")
        let boundedExpr = try XCTUnwrap(FTSQueryBuilder.buildMatchExpression(for: twentyTokens))
        XCTAssertEqual(boundedExpr.split(separator: " ").count, FTSQueryBuilder.maxTokenCount)

        // Execute all challenging queries against real SQLite FTS5
        let db = track(try BrowserDatabase(databaseURL: makeDatabaseURL()))

        let engID = BrowserSpace.engineeringID
        try await db.recordHistoryVisit(
            spaceID: engID,
            url: "https://example.org/a?x=1",
            title: "Foo \"Bar\" Baz Guide",
            visitedAt: Date()
        )
        try await db.recordHistoryVisit(
            spaceID: engID,
            url: "https://tokyo.example.org/cafes",
            title: "Best Cafés in 東京",
            visitedAt: Date()
        )
        _ = try await db.upsertBookmark(
            BookmarkRecord(
                spaceID: engID,
                title: "Not Or And Near Operators",
                url: "https://example.org/operators"
            )
        )

        let quotedURLHits = try await db.searchHistory(
            spaceID: engID,
            query: "\"https://example.org/a?x=1\"",
            limit: 10
        )
        XCTAssertEqual(quotedURLHits.count, 1)
        XCTAssertEqual(quotedURLHits.first?.url, "https://example.org/a?x=1")

        let embeddedQuoteHits = try await db.searchHistory(
            spaceID: engID,
            query: "foo \"bar\" baz",
            limit: 10
        )
        XCTAssertEqual(embeddedQuoteHits.count, 1)

        let unicodeCafeHits = try await db.searchHistory(spaceID: engID, query: "cafés", limit: 10)
        XCTAssertEqual(unicodeCafeHits.count, 1)
        XCTAssertEqual(unicodeCafeHits.first?.url, "https://tokyo.example.org/cafes")

        let cjkHits = try await db.searchHistory(spaceID: engID, query: "東京", limit: 10)
        XCTAssertEqual(cjkHits.count, 1)

        let operatorHits = try await db.searchBookmarks(
            spaceID: engID,
            query: "NOT OR AND NEAR",
            limit: 10
        )
        XCTAssertEqual(operatorHits.count, 1)

        // Punctuation-only & empty skip FTS cleanly without throwing
        let quotedPunctHistory = try await db.searchHistory(spaceID: engID, query: "\"???...\"", limit: 10)
        let emptyHistory = try await db.searchHistory(spaceID: engID, query: "", limit: 10)
        let punctBookmarks = try await db.searchBookmarks(spaceID: engID, query: "???...", limit: 10)
        XCTAssertTrue(quotedPunctHistory.isEmpty)
        XCTAssertTrue(emptyHistory.isEmpty)
        XCTAssertTrue(punctBookmarks.isEmpty)
        try await db.close()
    }

    // MARK: - 7. Corrupt Database Preservation & Recovery

    func testCorruptDatabaseIsPreservedUntouchedAndRecoveredCleanly() async throws {
        let dbURL = makeDatabaseURL(name: "corrupt-test.sqlite")
        let corruptBytes = Data("NOT-A-VALID-SQLITE-DATABASE-HEADER-BYTES-1234567890".utf8)
        let corruptWALBytes = Data("CORRUPT-WAL-SIDECAR-BYTES".utf8)
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")

        try corruptBytes.write(to: dbURL)
        try corruptWALBytes.write(to: walURL)

        let recoveredDB = track(try BrowserDatabase.openOrRecover(at: dbURL))

        let rawNotice = await recoveredDB.recoveryNotice
        let notice = try XCTUnwrap(rawNotice)
        XCTAssertFalse(notice.usingTemporarySession)
        XCTAssertFalse(notice.reason.isEmpty)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: notice.corruptBackupURL.path),
            "Corrupt original database must be preserved at backup path"
        )

        let preservedBytes = try Data(contentsOf: notice.corruptBackupURL)
        XCTAssertEqual(
            preservedBytes,
            corruptBytes,
            "Preserved corrupt database backup must match original bytes exactly"
        )

        let preservedWALURL = URL(fileURLWithPath: notice.corruptBackupURL.path + "-wal")
        XCTAssertTrue(FileManager.default.fileExists(atPath: preservedWALURL.path))
        XCTAssertEqual(try Data(contentsOf: preservedWALURL), corruptWALBytes)

        // Verify the recovered database is completely functional.
        let mode = try await recoveredDB.journalMode()
        XCTAssertEqual(mode.lowercased(), "wal")
        let fkEnabled = try await recoveredDB.foreignKeysEnabled()
        XCTAssertTrue(fkEnabled)

        try await recoveredDB.recordHistoryVisit(
            spaceID: BrowserSpace.engineeringID,
            url: "https://recovered.example.org/",
            title: "Recovered Entry",
            visitedAt: Date()
        )
        let hits = try await recoveredDB.searchHistory(
            spaceID: BrowserSpace.engineeringID,
            query: "Recovered",
            limit: 5
        )
        XCTAssertEqual(hits.count, 1)
        try await recoveredDB.close()

        // Also test temporary-session fallback recovery path.
        let tempTestURL = makeDatabaseURL(name: "corrupt-temp-fallback.sqlite")
        try corruptBytes.write(to: tempTestURL)
        let tempRecoveredDB = track(try BrowserDatabase.openOrRecover(
            at: tempTestURL,
            preferTemporaryFallback: true
        ))
        let tempRecoveryDBURL = await tempRecoveredDB.databaseURL
        trackedExtraTempDirectories.append(tempRecoveryDBURL.deletingLastPathComponent())

        let rawTempNotice = await tempRecoveredDB.recoveryNotice
        let tempNotice = try XCTUnwrap(rawTempNotice)
        XCTAssertTrue(tempNotice.usingTemporarySession)
        XCTAssertEqual(try Data(contentsOf: tempNotice.corruptBackupURL), corruptBytes)
        try await tempRecoveredDB.closeStorage()

        // Regression test: valid `.sqlite` database paired with a corrupt `-wal` sidecar must
        // preserve both files untouched before SQLite ever opens or unlinks `-wal`.
        let validDBWithCorruptWALURL = makeDatabaseURL(name: "valid-db-corrupt-wal.sqlite")
        do {
            let cleanDB = track(try BrowserDatabase(databaseURL: validDBWithCorruptWALURL))
            try await cleanDB.recordHistoryVisit(
                spaceID: BrowserSpace.engineeringID,
                url: "https://pre-crash.example.org/",
                title: "Pre-Crash Entry",
                visitedAt: Date()
            )
            try await cleanDB.closeStorage()
        }
        let originalValidDBBytes = try Data(contentsOf: validDBWithCorruptWALURL)
        let badWALURL = URL(fileURLWithPath: validDBWithCorruptWALURL.path + "-wal")
        let badWALBytes = Data("CORRUPT-WAL-HEADER-BYTES-SHOULD-BE-PRESERVED-UNTOUCHED".utf8)
        try badWALBytes.write(to: badWALURL)

        let recoveredFromBadWAL = track(try BrowserDatabase.openOrRecover(at: validDBWithCorruptWALURL))
        let rawWALNotice = await recoveredFromBadWAL.recoveryNotice
        let walNotice = try XCTUnwrap(rawWALNotice)
        XCTAssertEqual(try Data(contentsOf: walNotice.corruptBackupURL), originalValidDBBytes)
        let backedUpBadWALURL = URL(fileURLWithPath: walNotice.corruptBackupURL.path + "-wal")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backedUpBadWALURL.path))
        XCTAssertEqual(try Data(contentsOf: backedUpBadWALURL), badWALBytes)
        try await recoveredFromBadWAL.close()
    }

    // MARK: - 8. Atomic Session Snapshot Save/Restore & Start Favorites

    func testAtomicSessionSnapshotSaveRestoreAndObsoleteCleanup() async throws {
        let dbURL = makeDatabaseURL(name: "session.sqlite")

        let engID = BrowserSpace.engineeringID
        let designID = BrowserSpace.designID
        let readingID = BrowserSpace.readingID

        let pin1 = GlobalPin(id: UUID(), url: "https://swift.org/", title: "Swift", sortOrder: 0)
        let pin2 = GlobalPin(id: UUID(), url: "https://webkit.org/", title: "WebKit", sortOrder: 1)

        let engPinTab = SavedTabRecord(
            id: UUID(),
            spaceID: engID,
            pinID: pin1.id,
            title: "Swift",
            url: "https://swift.org/",
            sortOrder: 0,
            lastActiveAt: Date(timeIntervalSince1970: 1_700_000_010)
        )
        let engNormalTab = SavedTabRecord(
            id: UUID(),
            spaceID: engID,
            pinID: nil,
            title: "Architecture Spec",
            url: "https://example.org/spec",
            sortOrder: 1,
            lastActiveAt: Date(timeIntervalSince1970: 1_700_000_020)
        )
        let engStartTab = SavedTabRecord(
            id: UUID(),
            spaceID: engID,
            pinID: nil,
            title: "Start Page",
            url: nil,
            sortOrder: 2,
            lastActiveAt: Date(timeIntervalSince1970: 1_700_000_030)
        )
        let designTab = SavedTabRecord(
            id: UUID(),
            spaceID: designID,
            pinID: pin2.id,
            title: "WebKit",
            url: "https://webkit.org/",
            sortOrder: 0,
            lastActiveAt: Date(timeIntervalSince1970: 1_700_000_040)
        )
        let readingStartTab = SavedTabRecord(
            id: UUID(),
            spaceID: readingID,
            pinID: nil,
            title: "Start Page",
            url: nil,
            sortOrder: 0,
            lastActiveAt: Date(timeIntervalSince1970: 1_700_000_050)
        )

        let initialSnapshot = SessionSnapshot(
            spaces: BrowserSpace.defaultSeeds,
            globalPins: [pin1, pin2],
            savedTabs: [engPinTab, engNormalTab, engStartTab, designTab, readingStartTab],
            selectedTabBySpace: [
                engID: engNormalTab.id,
                designID: designTab.id,
                readingID: readingStartTab.id,
            ],
            activeSpaceID: designID
        )

        // First open: verify fresh DB returns nil snapshot, then persist snapshot + start favorites.
        do {
            let db1 = track(try BrowserDatabase(databaseURL: dbURL))
            let emptySnapshot = try await db1.loadSessionSnapshot()
            XCTAssertNil(emptySnapshot, "Fresh database without saved session must return nil")

            try await db1.saveSessionSnapshot(initialSnapshot)

            var slots = FavoriteSlot.emptySlots(for: engID, count: 6)
            slots[0] = FavoriteSlot(slotIndex: 0, spaceID: engID, title: "Swift Docs", url: "https://docs.swift.org/")
            slots[2] = FavoriteSlot(slotIndex: 2, spaceID: engID, title: "WebKit Blog", url: "https://webkit.org/blog/")
            try await db1.saveStartFavorites(spaceID: engID, slots: slots)

            try await db1.closeStorage()
        }

        // Second open (relaunch): verify full session restoration and start favorites.
        do {
            let db2 = track(try BrowserDatabase(databaseURL: dbURL))

            let restoredSnapshot = try await db2.loadSessionSnapshot()
            let restored = try XCTUnwrap(restoredSnapshot)
            XCTAssertEqual(restored.activeSpaceID, designID)
            XCTAssertEqual(restored.spaces, BrowserSpace.defaultSeeds)
            XCTAssertEqual(restored.globalPins, [pin1, pin2])
            XCTAssertEqual(restored.selectedTabBySpace[engID], engNormalTab.id)
            XCTAssertEqual(restored.selectedTabBySpace[designID], designTab.id)
            XCTAssertEqual(restored.selectedTabBySpace[readingID], readingStartTab.id)

            let restoredStartTabs = restored.savedTabs.filter { $0.url == nil }
            XCTAssertEqual(restoredStartTabs.count, 2, "NULL Start Page URLs must round-trip cleanly")
            XCTAssertEqual(restored.savedTabs.count, 5)

            let restoredFavorites = try await db2.listStartFavorites(spaceID: engID)
            XCTAssertEqual(restoredFavorites.count, 2)
            XCTAssertEqual(restoredFavorites[0].sortOrder, 0)
            XCTAssertEqual(restoredFavorites[0].url, "https://docs.swift.org/")
            XCTAssertEqual(restoredFavorites[1].sortOrder, 2)
            XCTAssertEqual(restoredFavorites[1].url, "https://webkit.org/blog/")

            // Save a second snapshot removing obsolete tabs and pin2.
            let updatedSnapshot = SessionSnapshot(
                spaces: BrowserSpace.defaultSeeds,
                globalPins: [pin1],
                savedTabs: [engPinTab, readingStartTab],
                selectedTabBySpace: [
                    engID: engPinTab.id,
                    readingID: readingStartTab.id,
                ],
                activeSpaceID: engID
            )
            try await db2.saveSessionSnapshot(updatedSnapshot)

            let reloadedSnapshot = try await db2.loadSessionSnapshot()
            let reloaded = try XCTUnwrap(reloadedSnapshot)
            XCTAssertEqual(reloaded.activeSpaceID, engID)
            XCTAssertEqual(reloaded.globalPins, [pin1])
            XCTAssertEqual(reloaded.savedTabs.map(\.id).sorted { $0.uuidString < $1.uuidString },
                           [engPinTab.id, readingStartTab.id].sorted { $0.uuidString < $1.uuidString })
            XCTAssertNil(reloaded.selectedTabBySpace[designID])
            XCTAssertEqual(reloaded.selectedTabBySpace[engID], engPinTab.id)
            try await db2.close()
        }
    }

    // MARK: - 9. Private Downloads Rejected & Never Written to SQLite

    func testPrivateDownloadsAreRejectedAndNeverPersisted() async throws {
        let db = track(try BrowserDatabase(databaseURL: makeDatabaseURL()))

        let engID = BrowserSpace.engineeringID
        let privateDownload = DownloadRecord(
            spaceID: engID,
            isPrivate: true,
            filename: "private-marker-998877.pdf",
            sourceOrigin: "https://private.example.org",
            totalBytes: 1024,
            receivedBytes: 1024,
            state: .completed
        )
        let normalDownload = DownloadRecord(
            spaceID: engID,
            isPrivate: false,
            filename: "../../normal-report.pdf",
            sourceOrigin: "https://normal.example.org",
            totalBytes: 2048,
            receivedBytes: 2048,
            state: .completed
        )

        try await db.upsertDownload(privateDownload)
        try await db.upsertDownload(normalDownload)

        let downloads = try await db.listDownloads(spaceID: engID)
        XCTAssertEqual(downloads.count, 1)
        XCTAssertEqual(downloads.first?.id, normalDownload.id)
        XCTAssertEqual(downloads.first?.filename, "normal-report.pdf")
        XCTAssertFalse(downloads.contains { $0.filename.contains("private-marker-998877") })
        try await db.close()
    }

    // MARK: - 10. PreferencesStore Isolation & PrivacyBoundary Utilities

    func testPreferencesStoreIsolationAndPrivacyBoundaryUtilities() throws {
        // Isolated PreferencesStore using hostedTest runtime (A07 & A31)
        let sessionID = UUID()
        let testRuntime = RuntimeEnvironment(
            mode: .hostedTest(sessionID: sessionID),
            identity: .expected
        )
        let expectedFileURL = try XCTUnwrap(testRuntime.preferencesFileURL())
        let tempRoot = FileManager.default.temporaryDirectory.standardizedFileURL.path
        XCTAssertTrue(
            expectedFileURL.standardizedFileURL.path.hasPrefix(tempRoot),
            "Isolated test preferences file must reside strictly inside temporaryDirectory"
        )

        let baselineStandardDefaultsData = UserDefaults.standard.data(forKey: PreferencesStore.settingsKey)
        let containerPreferencesDir = FileManager.default
            .urls(for: .libraryDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("Preferences", isDirectory: true)
        let suiteName = try XCTUnwrap(testRuntime.userDefaultsSuiteName)
        let forbiddenSuitePlistURL = containerPreferencesDir?
            .appendingPathComponent("\(suiteName).plist", isDirectory: false)

        let store = PreferencesStore(runtime: testRuntime)
        activePreferencesStores.append(store)

        XCTAssertTrue(store.isIsolated)
        XCTAssertEqual(store.fileURL, expectedFileURL)
        XCTAssertEqual(store.suiteName, "local.sequoia.browser.tests.\(sessionID.uuidString)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedFileURL.path))
        XCTAssertEqual(store.loadSettings(), .default)

        var customSettings = BrowserSettings.default
        customSettings.tabArchitecture = .compactTop
        customSettings.preferredTopLayout = .classicTop
        customSettings.paletteID = .obsidianCyan
        customSettings.vibrancyID = .thin
        customSettings.cornerRadiusID = .soft
        customSettings.searchProvider = SearchProviderConfig(engine: .brave)
        store.saveSettings(customSettings)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: expectedFileURL.path),
            "Isolated PreferencesStore must write JSON strictly to runtime.preferencesFileURL()"
        )
        XCTAssertEqual(store.loadSettings(), customSettings)

        // Fresh instance reading the same isolated file must observe the persisted settings.
        let reloadedStore = PreferencesStore(runtime: testRuntime)
        XCTAssertEqual(reloadedStore.loadSettings(), customSettings)

        // Verify UserDefaults.standard was NEVER modified and no suite plist leaked into container Preferences/.
        XCTAssertEqual(
            UserDefaults.standard.data(forKey: PreferencesStore.settingsKey),
            baselineStandardDefaultsData,
            "Hosted test PreferencesStore must never mutate UserDefaults.standard"
        )
        if let forbiddenSuitePlistURL {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: forbiddenSuitePlistURL.path),
                "Hosted test PreferencesStore must never create suite .plist files in container Preferences/"
            )
        }

        // Verify removeIsolatedSuite deletes the isolated JSON file cleanly.
        store.removeIsolatedSuite()
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedFileURL.path))
        XCTAssertEqual(store.loadSettings(), .default)

        // Verify explicit init(fileURL:) and legacy init(suiteName:) also remain strictly file-isolated.
        let explicitFileURL = tempRootURL.appendingPathComponent("explicit-prefs.json", isDirectory: false)
        let explicitStore = PreferencesStore(fileURL: explicitFileURL)
        activePreferencesStores.append(explicitStore)
        XCTAssertNil(explicitStore.suiteName)
        XCTAssertEqual(explicitStore.fileURL, explicitFileURL)
        explicitStore.saveSettings(customSettings)
        XCTAssertEqual(explicitStore.loadSettings(), customSettings)
        explicitStore.removeIsolatedSuite()
        XCTAssertFalse(FileManager.default.fileExists(atPath: explicitFileURL.path))

        let legacySuiteName = "local.sequoia.browser.legacy.\(UUID().uuidString)"
        let legacyStore = PreferencesStore(suiteName: legacySuiteName)
        activePreferencesStores.append(legacyStore)
        let legacyFileURL = try XCTUnwrap(legacyStore.fileURL)
        XCTAssertTrue(legacyFileURL.standardizedFileURL.path.hasPrefix(tempRoot))
        legacyStore.saveSettings(customSettings)
        XCTAssertEqual(legacyStore.loadSettings(), customSettings)
        if let containerPreferencesDir {
            let legacyPlist = containerPreferencesDir.appendingPathComponent("\(legacySuiteName).plist")
            XCTAssertFalse(FileManager.default.fileExists(atPath: legacyPlist.path))
        }
        legacyStore.removeIsolatedSuite()
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyFileURL.path))
        XCTAssertEqual(
            UserDefaults.standard.data(forKey: PreferencesStore.settingsKey),
            baselineStandardDefaultsData
        )

        // PrivacyBoundary identity checks
        XCTAssertTrue(PrivacyBoundary.isEligibleForPersistence(identity: .space(BrowserSpace.engineeringID)))
        XCTAssertFalse(PrivacyBoundary.isEligibleForPersistence(identity: .privateSession(UUID())))

        // PrivacyBoundary URL & OAuth callback secret filtering
        XCTAssertFalse(PrivacyBoundary.isEligibleForPersistence(url: nil))
        XCTAssertFalse(PrivacyBoundary.isEligibleForPersistence(url: URL(string: "javascript:alert(1)")))
        XCTAssertFalse(PrivacyBoundary.isEligibleForPersistence(url: URL(string: "file:///tmp/secret.txt")))
        XCTAssertFalse(PrivacyBoundary.isEligibleForPersistence(url: URL(string: "https://user:pass@example.org/")))
        XCTAssertFalse(PrivacyBoundary.isEligibleForPersistence(url: URL(string: "https://app.example.org/cb?code=oauth123&state=xyz")))
        XCTAssertFalse(PrivacyBoundary.isEligibleForPersistence(url: URL(string: "https://app.example.org/#access_token=secret_jwt")))
        XCTAssertFalse(PrivacyBoundary.isEligibleForPersistence(url: URL(string: "https://app.example.org/login?id_token=eyJhbGci")))
        XCTAssertFalse(PrivacyBoundary.isEligibleForSharedPin(url: URL(string: "https://app.example.org/oauth/callback")))
        XCTAssertTrue(PrivacyBoundary.isEligibleForPersistence(url: URL(string: "https://example.org/issues?video=1#reader")))
        XCTAssertTrue(PrivacyBoundary.isEligibleForSharedPin(url: URL(string: "https://github.com/Harshkhurdi/browser-")))

        // Download filename sanitization (A26 authoritative sanitizer)
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("../../evil.txt"), "evil.txt")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("C:\\Windows\\System32\\bad.exe"), "bad.exe")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("folder:nested/report.pdf"), "report.pdf")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("..."), "download")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("   "), "download")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename(".hidden-file"), "hidden-file")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("invoice\u{202E}fdp.exe"), "invoicefdp.exe")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("safe\0name.txt"), "safename.txt")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("bad?name*with\"chars<and>|pipe.txt"), "badnamewithcharsandpipe.txt")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("? * \" < > |"), "download")

        let longFilename = String(repeating: "a", count: 250) + ".pdf"
        let sanitizedLong = PrivacyBoundary.sanitizeDownloadFilename(longFilename)
        XCTAssertLessThanOrEqual(sanitizedLong.count, PrivacyBoundary.maxFilenameLength)
        XCTAssertTrue(sanitizedLong.hasSuffix(".pdf"))

        // A58: Custom search template validation in PreferencesStore
        let templateStoreURL = tempRootURL.appendingPathComponent("search-template-prefs.json", isDirectory: false)
        let templateStore = PreferencesStore(fileURL: templateStoreURL)
        activePreferencesStores.append(templateStore)

        let invalidTemplates = [
            "http://insecure.example.org/?q={query}",
            "javascript:alert('{query}')",
            "https://user:pass@example.org/?q={query}",
            "https://missing-placeholder.example.org/?q=test",
            "   ",
        ]
        for invalid in invalidTemplates {
            var badSettings = BrowserSettings.default
            badSettings.searchProvider = SearchProviderConfig(engine: .custom, customTemplate: invalid)
            templateStore.saveSettings(badSettings)
            let loaded = templateStore.loadSettings()
            XCTAssertEqual(loaded.searchProvider.engine, .duckDuckGo, "Invalid custom template must fall back to DuckDuckGo: \(invalid)")
            XCTAssertNil(loaded.searchProvider.customTemplate)
        }

        var validCustomSettings = BrowserSettings.default
        validCustomSettings.searchProvider = SearchProviderConfig(
            engine: .custom,
            customTemplate: "https://search.example.org/query?q={query}"
        )
        templateStore.saveSettings(validCustomSettings)
        XCTAssertEqual(templateStore.loadSettings().searchProvider, validCustomSettings.searchProvider)
        templateStore.removeIsolatedSuite()

        // Collision-free download destination resolution
        let desired = tempRootURL.appendingPathComponent("archive.zip")
        XCTAssertEqual(PrivacyBoundary.resolveCollisionFreeDestination(desiredURL: desired), desired)

        try Data("v0".utf8).write(to: desired)
        let firstCollision = PrivacyBoundary.resolveCollisionFreeDestination(desiredURL: desired)
        XCTAssertEqual(firstCollision.lastPathComponent, "archive (1).zip")

        try Data("v1".utf8).write(to: firstCollision)
        let secondCollision = PrivacyBoundary.resolveCollisionFreeDestination(desiredURL: desired)
        XCTAssertEqual(secondCollision.lastPathComponent, "archive (2).zip")
    }

    // MARK: - 11. Full FTS5 Search Performance Benchmark (A32: 10,000 History + 1,000 Bookmarks + 100 Queries)

    func testFTS5SearchBenchmarkMedianLatencyUnderTenMilliseconds() async throws {
        let db = track(try BrowserDatabase(databaseURL: makeDatabaseURL(name: "benchmark.sqlite")))

        let engID = BrowserSpace.engineeringID
        let designID = BrowserSpace.designID
        let topics = [
            "swift", "webkit", "sqlite", "performance", "vibrancy",
            "architecture", "concurrency", "sandbox", "typography", "security",
        ]

        // Bulk-seed 10,000 history rows and 1,000 bookmarks inside a single transaction + FTS rebuild.
        try await db.executeTestWrite { rawDB in
            let baseTime = 1_700_000_000.0
            for i in 0..<10_000 {
                let space = i < 8_000 ? engID : designID
                let topic = topics[i % topics.count]
                let url = "https://bench.example.org/\(topic)/article-\(i)"
                let title = "Sequoia \(topic.capitalized) Guide #\(i)"
                try rawDB.execute(
                    sql: """
                    INSERT INTO history_entries(spaceId, url, title, visitCount, lastVisitedAt)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    arguments: [space.uuidString, url, title, (i % 5) + 1, baseTime + Double(i)]
                )
            }
            for i in 0..<1_000 {
                let space = i < 800 ? engID : designID
                let topic = topics[i % topics.count]
                let url = "https://docs.example.org/\(topic)/ref-\(i)"
                let title = "Reference \(topic.capitalized) Spec #\(i)"
                try rawDB.execute(
                    sql: """
                    INSERT INTO bookmarks(spaceId, title, url, isStartFavorite, sortOrder, createdAt)
                    VALUES (?, ?, ?, 0, ?, ?)
                    """,
                    arguments: [space.uuidString, title, url, i, baseTime + Double(i)]
                )
            }
        }
        try await db.rebuildFTSIndexes()

        let counts = try await db.ftsRowCounts()
        XCTAssertEqual(counts.history, 10_000)
        XCTAssertEqual(counts.bookmarks, 1_000)

        let queries = [
            "swift", "webkit", "sqlite", "perf", "vibran",
            "arch", "concur", "sand", "typo", "secur",
        ]

        // Warm up reader pool connection once before timing.
        _ = try await db.searchHistory(spaceID: engID, query: "swift", limit: 10)
        _ = try await db.searchBookmarks(spaceID: engID, query: "swift", limit: 10)

        let clock = ContinuousClock()
        var sqlOnlyLatenciesMs: [Double] = []
        var fullDecodedLatenciesMs: [Double] = []
        sqlOnlyLatenciesMs.reserveCapacity(100)
        fullDecodedLatenciesMs.reserveCapacity(100)

        for index in 0..<100 {
            let query = queries[index % queries.count]
            let matchExpr = try XCTUnwrap(FTSQueryBuilder.buildMatchExpression(for: query))

            // 1. Measure raw SQLite FTS5 SQL execution (history + bookmark MATCH without model decoding).
            let sqlElapsed = try await clock.measure {
                let hitCount = try await db.executeTestRead { rawDB in
                    let hRows = try Row.fetchAll(
                        rawDB,
                        sql: """
                        SELECT h.id, h.spaceId, h.url, h.title, h.visitCount, h.lastVisitedAt
                        FROM history_fts
                        JOIN history_entries h ON h.id = history_fts.rowid
                        WHERE history_fts MATCH ? AND h.spaceId = ?
                        ORDER BY bm25(history_fts), h.lastVisitedAt DESC
                        LIMIT 10
                        """,
                        arguments: [matchExpr, engID.uuidString]
                    )
                    let bRows = try Row.fetchAll(
                        rawDB,
                        sql: """
                        SELECT b.id, b.spaceId, b.title, b.url, b.isStartFavorite, b.sortOrder, b.createdAt
                        FROM bookmark_fts
                        JOIN bookmarks b ON b.id = bookmark_fts.rowid
                        WHERE bookmark_fts MATCH ? AND b.spaceId = ?
                        ORDER BY bm25(bookmark_fts), b.isStartFavorite DESC, b.sortOrder ASC, b.createdAt DESC
                        LIMIT 10
                        """,
                        arguments: [matchExpr, engID.uuidString]
                    )
                    return hRows.count + bRows.count
                }
                XCTAssertGreaterThan(hitCount, 0)
            }
            let sqlMs = Double(sqlElapsed.components.seconds) * 1_000.0
                + Double(sqlElapsed.components.attoseconds) / 1_000_000_000_000_000.0
            sqlOnlyLatenciesMs.append(sqlMs)

            // 2. Measure full end-to-end API (FTSQueryBuilder + SQLite FTS5 + Swift record decoding).
            let fullElapsed = try await clock.measure {
                let historyResults = try await db.searchHistory(spaceID: engID, query: query, limit: 10)
                let bookmarkResults = try await db.searchBookmarks(spaceID: engID, query: query, limit: 10)
                XCTAssertFalse(historyResults.isEmpty)
                XCTAssertFalse(bookmarkResults.isEmpty)
            }
            let fullMs = Double(fullElapsed.components.seconds) * 1_000.0
                + Double(fullElapsed.components.attoseconds) / 1_000_000_000_000_000.0
            fullDecodedLatenciesMs.append(fullMs)
        }

        let sortedSQL = sqlOnlyLatenciesMs.sorted()
        let sqlMedianMs = sortedSQL[sortedSQL.count / 2]
        let sqlP95Ms = sortedSQL[Int(Double(sortedSQL.count) * 0.95)]

        let sortedFull = fullDecodedLatenciesMs.sorted()
        let fullMedianMs = sortedFull[sortedFull.count / 2]
        let fullP95Ms = sortedFull[Int(Double(sortedFull.count) * 0.95)]

        print(
            String(
                format: "[BENCHMARK A32] 10k history + 1k bookmarks (100 queries): sqlOnly median=%.2fms p95=%.2fms | fullDecoded median=%.2fms p95=%.2fms",
                sqlMedianMs,
                sqlP95Ms,
                fullMedianMs,
                fullP95Ms
            )
        )

        XCTAssertLessThan(
            sqlMedianMs,
            10.0,
            "Expected median raw FTS5 SQL latency < 10ms, observed median=\(String(format: "%.2f", sqlMedianMs))ms p95=\(String(format: "%.2f", sqlP95Ms))ms"
        )
        XCTAssertLessThan(
            fullMedianMs,
            10.0,
            "Expected median decoded FTS5 query latency < 10ms, observed median=\(String(format: "%.2f", fullMedianMs))ms p95=\(String(format: "%.2f", fullP95Ms))ms"
        )
        try await db.close()
    }

    private func assertOpenOrRecoverFailsWithBusyLock(at lockedDBURL: URL) throws {
        let lockQueue = try DatabaseQueue(path: lockedDBURL.path)
        let lockAcquired = DispatchSemaphore(value: 0)
        let releaseLock = DispatchSemaphore(value: 0)
        let lockReleased = DispatchSemaphore(value: 0)

        let holderThread = Thread {
            defer { lockReleased.signal() }
            try? lockQueue.writeWithoutTransaction { rawDB in
                try rawDB.execute(sql: "BEGIN EXCLUSIVE TRANSACTION")
                lockAcquired.signal()
                releaseLock.wait()
                try rawDB.execute(sql: "ROLLBACK")
            }
        }
        holderThread.start()
        lockAcquired.wait()

        do {
            _ = try BrowserDatabase.openOrRecover(at: lockedDBURL, busyTimeoutMs: 120)
            releaseLock.signal()
            lockReleased.wait()
            try lockQueue.close()
            XCTFail("Expected busy/locked error while exclusive transaction is held")
        } catch {
            releaseLock.signal()
            lockReleased.wait()
            try lockQueue.close()
            XCTAssertEqual(
                BrowserDatabase.classifyOpenFailure(error),
                .busyOrLocked,
                "Exclusively locked DB must classify as .busyOrLocked, not corruption"
            )
        }
    }

    // MARK: - 12. A01: Non-Corruption Errors Never Move Healthy Databases

    func testNonCorruptionErrorsNeverMoveHealthyDatabase() async throws {
        // Case 1: Busy / exclusively locked DB must classify as .busyOrLocked and leave DB untouched.
        let lockedDBURL = makeDatabaseURL(name: "locked-healthy.sqlite")
        do {
            let db = track(try BrowserDatabase(databaseURL: lockedDBURL))
            try await db.recordHistoryVisit(
                spaceID: BrowserSpace.engineeringID,
                url: "https://healthy.example.org/locked",
                title: "Healthy Locked Entry",
                visitedAt: Date()
            )
            try await db.closeStorage()
        }

        try assertOpenOrRecoverFailsWithBusyLock(at: lockedDBURL)

        let entriesAfterLock = try FileManager.default.contentsOfDirectory(atPath: tempRootURL.path)
        XCTAssertFalse(
            entriesAfterLock.contains { $0.contains(".corrupt-") },
            "Locked DB must NEVER be moved to a .corrupt- backup"
        )

        let reopenedAfterLock = track(try BrowserDatabase.openOrRecover(at: lockedDBURL))
        let lockNotice = await reopenedAfterLock.recoveryNotice
        XCTAssertNil(lockNotice)
        let lockedRows = try await reopenedAfterLock.listRecentHistory(spaceID: BrowserSpace.engineeringID, limit: 10)
        XCTAssertEqual(lockedRows.count, 1)
        XCTAssertEqual(lockedRows.first?.title, "Healthy Locked Entry")
        try await reopenedAfterLock.closeStorage()

        // Case 2: Permission / read-only file must classify as .permissionOrReadOnly and leave DB untouched.
        let roDir = tempRootURL.appendingPathComponent("ro-db-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        let roDBURL = roDir.appendingPathComponent("healthy-ro.sqlite", isDirectory: false)
        do {
            let db = track(try BrowserDatabase(databaseURL: roDBURL))
            try await db.recordHistoryVisit(
                spaceID: BrowserSpace.engineeringID,
                url: "https://healthy.example.org/readonly",
                title: "Healthy ReadOnly Entry",
                visitedAt: Date()
            )
            try await db.closeStorage()
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: roDBURL.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: roDBURL.path)
        }

        do {
            _ = try BrowserDatabase.openOrRecover(at: roDBURL, busyTimeoutMs: 120)
            XCTFail("Expected permission error for unreadable database file")
        } catch {
            XCTAssertEqual(
                BrowserDatabase.classifyOpenFailure(error),
                .permissionOrReadOnly,
                "Permission error must classify as .permissionOrReadOnly, not corruption"
            )
        }

        let roEntries = try FileManager.default.contentsOfDirectory(atPath: roDir.path)
        XCTAssertFalse(
            roEntries.contains { $0.contains(".corrupt-") },
            "Unreadable healthy DB must NEVER be moved to a .corrupt- backup"
        )

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: roDBURL.path)
        let reopenedAfterRO = track(try BrowserDatabase.openOrRecover(at: roDBURL))
        let roNotice = await reopenedAfterRO.recoveryNotice
        XCTAssertNil(roNotice)
        let roRows = try await reopenedAfterRO.listRecentHistory(spaceID: BrowserSpace.engineeringID, limit: 10)
        XCTAssertEqual(roRows.count, 1)
        XCTAssertEqual(roRows.first?.title, "Healthy ReadOnly Entry")
        try await reopenedAfterRO.close()
    }

    // MARK: - 13. A02: Backup SHA-256 Verification & Sidecar Rollback on Failure

    func testBackupIntegritySHA256AndSidecarRollbackOnFailure() throws {
        let dbURL = makeDatabaseURL(name: "backup-rollback.sqlite")
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        let shmURL = URL(fileURLWithPath: dbURL.path + "-shm")

        let dbPayload = Data("CORRUPT-MAIN-DATABASE-BYTES-A02".utf8)
        let walPayload = Data("CORRUPT-WAL-SIDECAR-BYTES-A02".utf8)
        let shmPayload = Data("CORRUPT-SHM-SIDECAR-BYTES-A02".utf8)
        try dbPayload.write(to: dbURL)
        try walPayload.write(to: walURL)
        try shmPayload.write(to: shmURL)

        let (origDBSize, origDBHash) = try BrowserDatabase.sha256AndByteCount(of: dbURL)
        let (origWALSize, origWALHash) = try BrowserDatabase.sha256AndByteCount(of: walURL)
        let (origSHMSize, origSHMHash) = try BrowserDatabase.sha256AndByteCount(of: shmURL)

        // Inject a failure during `-shm` backup AFTER main DB and `-wal` already moved -> must roll back cleanly.
        struct SimulatedSidecarFailure: Error {}
        do {
            _ = try BrowserDatabase.preserveCorruptDatabase(
                at: dbURL,
                onBeforeSidecarBackup: { suffix in
                    if suffix == "-shm" {
                        throw SimulatedSidecarFailure()
                    }
                }
            )
            XCTFail("Expected backup to fail when sidecar backup fails")
        } catch let error as BrowserDatabaseError {
            XCTAssertEqual(error.failureKind, .backupFailed)
        }

        // Original main DB, -wal, and -shm must all be back at their original paths with identical SHA-256 digests.
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: walURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: shmURL.path))
        let (restoredDBSize, restoredDBHash) = try BrowserDatabase.sha256AndByteCount(of: dbURL)
        let (restoredWALSize, restoredWALHash) = try BrowserDatabase.sha256AndByteCount(of: walURL)
        let (restoredSHMSize, restoredSHMHash) = try BrowserDatabase.sha256AndByteCount(of: shmURL)
        XCTAssertEqual(restoredDBSize, origDBSize)
        XCTAssertEqual(restoredDBHash, origDBHash)
        XCTAssertEqual(restoredWALSize, origWALSize)
        XCTAssertEqual(restoredWALHash, origWALHash)
        XCTAssertEqual(restoredSHMSize, origSHMSize)
        XCTAssertEqual(restoredSHMHash, origSHMHash)

        // Normal backup without injected error moves all three files cleanly and leaves zero stale sidecars.
        let backupURL = try BrowserDatabase.preserveCorruptDatabase(at: dbURL)
        let backupWALURL = URL(fileURLWithPath: backupURL.path + "-wal")
        let backupSHMURL = URL(fileURLWithPath: backupURL.path + "-shm")

        XCTAssertFalse(FileManager.default.fileExists(atPath: dbURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: walURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shmURL.path))

        let (_, backedUpDBHash) = try BrowserDatabase.sha256AndByteCount(of: backupURL)
        let (_, backedUpWALHash) = try BrowserDatabase.sha256AndByteCount(of: backupWALURL)
        let (_, backedUpSHMHash) = try BrowserDatabase.sha256AndByteCount(of: backupSHMURL)
        XCTAssertEqual(backedUpDBHash, origDBHash)
        XCTAssertEqual(backedUpWALHash, origWALHash)
        XCTAssertEqual(backedUpSHMHash, origSHMHash)
    }

    // MARK: - 14. A03 & A30: ManagedBrowserStorage Degraded State & Retry Recovery

    func testManagedBrowserStorageDegradedStateAndRetryRecovery() async throws {
        let lockedDir = tempRootURL.appendingPathComponent("managed-unwritable", isDirectory: true)
        try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: lockedDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedDir.path)
        }

        let targetDBURL = lockedDir.appendingPathComponent("sequoia.sqlite", isDirectory: false)
        let managed = track(ManagedBrowserStorage(databaseURL: targetDBURL, busyTimeoutMs: 120))

        // Synchronous init performs ZERO I/O; initial state must be .initializing.
        let initialState = await managed.availabilityState
        XCTAssertEqual(initialState, .initializing)
        XCTAssertFalse(initialState.isPersistent)

        // First initialization against unwritable directory enters .degradedTemporary.
        let degradedState = await managed.initializeStorageIfNeeded()
        if case .degradedTemporary(let kind, let reason, let canRetry) = degradedState {
            XCTAssertEqual(kind, .permissionOrReadOnly)
            XCTAssertFalse(reason.isEmpty)
            XCTAssertTrue(canRetry)
        } else {
            XCTFail("Expected .degradedTemporary state, observed \(degradedState)")
        }

        // Operations in degraded state MUST throw StorageRuntimeError.unavailable (never silent fake success).
        do {
            try await managed.recordHistoryVisit(
                spaceID: BrowserSpace.engineeringID,
                url: "https://example.org/degraded",
                title: "Should Fail",
                visitedAt: Date()
            )
            XCTFail("Expected StorageRuntimeError.unavailable while storage is degraded")
        } catch let error as StorageRuntimeError {
            if case .unavailable = error {
                // Expected.
            } else {
                XCTFail("Expected .unavailable error, got \(error)")
            }
        }

        // Restore write permission and retry -> recovers to .ready and persists cleanly.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedDir.path)
        let recoveredState = await managed.retryStorageInitialization()
        XCTAssertEqual(recoveredState, .ready)
        XCTAssertTrue(recoveredState.isPersistent)

        try await managed.recordHistoryVisit(
            spaceID: BrowserSpace.engineeringID,
            url: "https://example.org/recovered",
            title: "Recovered Write",
            visitedAt: Date()
        )
        let hits = try await managed.searchHistory(
            spaceID: BrowserSpace.engineeringID,
            query: "Recovered",
            limit: 5
        )
        XCTAssertEqual(hits.count, 1)
        try await managed.close()
    }

    // MARK: - 15. A05: Scoped Data Clearing Preserves Bookmarks & Tabs by Default

    func testScopedDataClearingPreservesBookmarksAndTabsByDefault() async throws {
        let db = track(try BrowserDatabase(databaseURL: makeDatabaseURL(name: "scoped-clear.sqlite")))
        let engID = BrowserSpace.engineeringID
        let designID = BrowserSpace.designID

        try await db.recordHistoryVisit(spaceID: engID, url: "https://example.org/h1", title: "History One", visitedAt: Date())
        try await db.recordHistoryVisit(spaceID: designID, url: "https://example.org/h2", title: "History Two", visitedAt: Date())
        try await db.upsertDownload(DownloadRecord(spaceID: engID, filename: "file1.zip", state: .completed))
        _ = try await db.upsertBookmark(BookmarkRecord(spaceID: engID, title: "Saved Engineering Bookmark", url: "https://example.org/bm1"))
        _ = try await db.upsertBookmark(BookmarkRecord(spaceID: designID, title: "Saved Design Bookmark", url: "https://example.org/bm2"))

        var engSlots = FavoriteSlot.emptySlots(for: engID, count: 6)
        engSlots[0] = FavoriteSlot(slotIndex: 0, spaceID: engID, title: "Start Fav", url: "https://example.org/fav1")
        try await db.saveStartFavorites(spaceID: engID, slots: engSlots)

        let pin = GlobalPin(id: UUID(), url: "https://swift.org/", title: "Swift", sortOrder: 0)
        let engTab = SavedTabRecord(id: UUID(), spaceID: engID, pinID: pin.id, isPinned: true, title: "Swift", url: "https://swift.org/", sortOrder: 0)
        let designTab = SavedTabRecord(id: UUID(), spaceID: designID, isPinned: false, title: "Design Tab", url: "https://example.org/design", sortOrder: 0)
        try await db.saveSessionSnapshot(
            SessionSnapshot(
                spaces: BrowserSpace.defaultSeeds,
                globalPins: [pin],
                savedTabs: [engTab, designTab],
                selectedTabBySpace: [engID: engTab.id, designID: designTab.id],
                activeSpaceID: engID
            )
        )

        // Default DataClearingScope clears history & downloads while PRESERVING bookmarks, favorites, tabs, and pins.
        try await db.clearAllNormalData(scope: DataClearingScope())

        let afterDefaultCounts = try await db.ftsRowCounts()
        XCTAssertEqual(afterDefaultCounts.history, 0)
        XCTAssertEqual(afterDefaultCounts.bookmarks, 3, "Default scope must preserve bookmarks and Start Page favorites")

        let downloadsAfterDefault = try await db.listDownloads(spaceID: engID)
        XCTAssertTrue(downloadsAfterDefault.isEmpty)

        let preservedBookmarks = try await db.listBookmarks(spaceID: engID)
        XCTAssertEqual(preservedBookmarks.count, 2)
        let preservedFavs = try await db.listStartFavorites(spaceID: engID)
        XCTAssertEqual(preservedFavs.count, 1)
        let preservedSnapshot = try await db.loadSessionSnapshot()
        XCTAssertNotNil(preservedSnapshot)
        XCTAssertEqual(preservedSnapshot?.savedTabs.count, 2)
        XCTAssertEqual(preservedSnapshot?.globalPins.count, 1)

        // Opt-in Space-scoped clearing of bookmarks & tabs removes ONLY Engineering's data.
        try await db.clearSpaceData(
            spaceID: engID,
            scope: DataClearingScope(
                clearHistory: false,
                clearSiteData: false,
                clearDownloads: false,
                clearBookmarksAndFavorites: true,
                clearSavedTabsAndPins: true
            )
        )
        let engBookmarksAfterSpaceClear = try await db.listBookmarks(spaceID: engID)
        let designBookmarksAfterSpaceClear = try await db.listBookmarks(spaceID: designID)
        XCTAssertTrue(engBookmarksAfterSpaceClear.isEmpty)
        XCTAssertEqual(designBookmarksAfterSpaceClear.count, 1)
        let countsAfterSpaceClear = try await db.ftsRowCounts()
        XCTAssertEqual(countsAfterSpaceClear.bookmarks, 1)

        // Opt-in full clearAllNormalData clears everything cleanly including FTS.
        try await db.clearAllNormalData(
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: true,
                clearDownloads: true,
                clearBookmarksAndFavorites: true,
                clearSavedTabsAndPins: true
            )
        )
        let finalCounts = try await db.ftsRowCounts()
        XCTAssertEqual(finalCounts.history, 0)
        XCTAssertEqual(finalCounts.bookmarks, 0)
        let finalSnapshot = try await db.loadSessionSnapshot()
        XCTAssertNil(finalSnapshot)
        try await db.close()
    }

    // MARK: - 16. A06 & A45: Auth-Secret URL & JWT Title Blocking (While Public Google URLs Work)

    func testAuthSecretURLsAndJWTTitlesBlockedWhilePublicGoogleURLsAllowed() async throws {
        // Public Google URLs must remain fully persistable.
        let allowedPublicURLs = [
            "https://mail.google.com/mail/u/0/",
            "https://drive.google.com/drive/my-drive",
            "https://docs.google.com/document/d/1AbCdEfG/edit",
            "https://calendar.google.com/",
            "https://youtube.com/watch?v=dQw4w9WgXcQ",
            "https://gemini.google.com/app",
            "https://accounts.google.com/",
        ]
        for urlString in allowedPublicURLs {
            XCTAssertTrue(
                PrivacyBoundary.isEligibleForPersistence(urlString: urlString),
                "Ordinary public URL must be persistable: \(urlString)"
            )
            XCTAssertTrue(PrivacyBoundary.isSafeForExternalBrowserHandoff(url: URL(string: urlString)))
        }

        // Transient OAuth/SSO callback secrets must be rejected everywhere.
        let blockedAuthURLs = [
            "https://app.example.org/cb?code=CANARY_CODE_999",
            "https://app.example.org/#access_token=CANARY_ACCESS_TOKEN",
            "https://app.example.org/oauth/callback?state=CANARY_STATE",
            "https://accounts.google.com/signin/oauth/consent?state=xyz&authuser=0",
            "https://app.example.org/sso?samlresponse=CANARY_SAML",
            "https://app.example.org/login?auth_code=CANARY_AUTH",
            "https://app.example.org/session?sid=CANARY_SID",
        ]
        for urlString in blockedAuthURLs {
            XCTAssertFalse(
                PrivacyBoundary.isEligibleForPersistence(urlString: urlString),
                "Auth-secret callback URL must NEVER be persistable: \(urlString)"
            )
            XCTAssertFalse(PrivacyBoundary.isSafeForExternalBrowserHandoff(url: URL(string: urlString)))
        }

        // A48 external handoff also refuses disallowed schemes & credentials.
        XCTAssertFalse(PrivacyBoundary.isSafeForExternalBrowserHandoff(url: URL(string: "javascript:alert(1)")))
        XCTAssertFalse(PrivacyBoundary.isSafeForExternalBrowserHandoff(url: URL(string: "file:///etc/passwd")))
        XCTAssertFalse(PrivacyBoundary.isSafeForExternalBrowserHandoff(url: URL(string: "https://user:pass@example.org/")))

        // Sensitive title detection & sanitization
        let jwtTitle = "Auth eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.signature"
        XCTAssertTrue(PrivacyBoundary.isSensitiveAuthTitle(jwtTitle))
        XCTAssertTrue(PrivacyBoundary.isSensitiveAuthTitle("Bearer secret_token_1234567890"))
        XCTAssertTrue(PrivacyBoundary.isSensitiveAuthTitle("Callback access_token=CANARY"))
        XCTAssertEqual(
            PrivacyBoundary.sanitizedTitle(jwtTitle, fallbackURL: URL(string: "https://mail.google.com/mail/u/0/")),
            "mail.google.com"
        )

        // Download origin sanitization (strictly scheme://host[:port], strips path/query/fragment)
        XCTAssertEqual(
            PrivacyBoundary.sanitizedDownloadOrigin(from: URL(string: "https://files.example.org:443/path/dl.zip?token=CANARY#frag")),
            "https://files.example.org"
        )
        XCTAssertEqual(
            PrivacyBoundary.sanitizedDownloadOrigin(from: URL(string: "http://127.0.0.1:8766/dl?code=CANARY")),
            "http://127.0.0.1:8766"
        )
        XCTAssertNil(PrivacyBoundary.sanitizedDownloadOrigin(from: URL(string: "https://user:pass@files.example.org/dl.zip")))
        XCTAssertNil(PrivacyBoundary.sanitizedDownloadOrigin(from: URL(string: "file:///tmp/dl.zip")))

        // Verify BrowserDatabase enforces guards across bookmarks, favorites, history, and saved tabs.
        let db = track(try BrowserDatabase(databaseURL: makeDatabaseURL(name: "auth-guard.sqlite")))
        let engID = BrowserSpace.engineeringID

        // Bookmarking an auth-callback URL must throw StorageRuntimeError.rejectedByPrivacyPolicy.
        do {
            _ = try await db.upsertBookmark(
                BookmarkRecord(
                    spaceID: engID,
                    title: "Leaked Callback",
                    url: "https://app.example.org/cb?code=CANARY_CODE"
                )
            )
            XCTFail("Expected auth-secret bookmark to be rejected")
        } catch let error as StorageRuntimeError {
            if case .rejectedByPrivacyPolicy = error {
                // Expected.
            } else {
                XCTFail("Unexpected StorageRuntimeError: \(error)")
            }
        }

        // Bookmarking public Gmail with a leaked JWT title succeeds and sanitizes the title!
        let gmailBM = try await db.upsertBookmark(
            BookmarkRecord(
                spaceID: engID,
                title: jwtTitle,
                url: "https://mail.google.com/mail/u/0/"
            )
        )
        XCTAssertEqual(gmailBM.title, "mail.google.com")
        let jwtBookmarkHits = try await db.searchBookmarks(spaceID: engID, query: "eyJhbGci", limit: 10)
        XCTAssertTrue(jwtBookmarkHits.isEmpty, "JWT secret must never enter bookmark_fts")

        // History with auth-callback URL is dropped; history with JWT title sanitizes title.
        try await db.recordHistoryVisit(
            spaceID: engID,
            url: "https://app.example.org/#access_token=CANARY_TOKEN",
            title: "OAuth Redirect",
            visitedAt: Date()
        )
        try await db.recordHistoryVisit(
            spaceID: engID,
            url: "https://drive.google.com/drive/my-drive",
            title: jwtTitle,
            visitedAt: Date()
        )
        let recentHistory = try await db.listRecentHistory(spaceID: engID, limit: 10)
        XCTAssertEqual(recentHistory.count, 1)
        XCTAssertEqual(recentHistory.first?.url, "https://drive.google.com/drive/my-drive")
        XCTAssertEqual(recentHistory.first?.title, "drive.google.com")
        let jwtHistoryHits = try await db.searchHistory(spaceID: engID, query: "eyJhbGci", limit: 10)
        XCTAssertTrue(jwtHistoryHits.isEmpty, "JWT secret must never enter history_fts")

        // Start favorites skip auth-callback URLs while preserving clean URLs.
        var slots = FavoriteSlot.emptySlots(for: engID, count: 6)
        slots[0] = FavoriteSlot(slotIndex: 0, spaceID: engID, title: "Bad", url: "https://app.example.org/oauth/callback?state=xyz")
        slots[1] = FavoriteSlot(slotIndex: 1, spaceID: engID, title: "Drive", url: "https://drive.google.com/drive/my-drive")
        try await db.saveStartFavorites(spaceID: engID, slots: slots)
        let favs = try await db.listStartFavorites(spaceID: engID)
        XCTAssertEqual(favs.count, 1)
        XCTAssertEqual(favs.first?.url, "https://drive.google.com/drive/my-drive")

        // Session snapshot strips auth-callback tab URLs and rejects auth-callback pins.
        let badTab = SavedTabRecord(
            id: UUID(),
            spaceID: engID,
            title: "Callback CANARY",
            url: "https://app.example.org/cb?code=CANARY_CODE",
            sortOrder: 0
        )
        let goodTab = SavedTabRecord(
            id: UUID(),
            spaceID: engID,
            title: jwtTitle,
            url: "https://mail.google.com/mail/u/0/",
            sortOrder: 1
        )
        try await db.saveSessionSnapshot(
            SessionSnapshot(
                spaces: BrowserSpace.defaultSeeds,
                globalPins: [GlobalPin(url: "https://app.example.org/cb?code=CANARY", title: "Bad Pin", sortOrder: 0)],
                savedTabs: [badTab, goodTab],
                selectedTabBySpace: [engID: goodTab.id],
                activeSpaceID: engID
            )
        )
        let rawSnap = try await db.loadSessionSnapshot()
        let snap = try XCTUnwrap(rawSnap)
        XCTAssertTrue(snap.globalPins.isEmpty)
        let restoredBadTab = try XCTUnwrap(snap.savedTabs.first { $0.id == badTab.id })
        XCTAssertNil(restoredBadTab.url, "Auth-callback tab URL must not be persisted")
        let restoredGoodTab = try XCTUnwrap(snap.savedTabs.first { $0.id == goodTab.id })
        XCTAssertEqual(restoredGoodTab.title, "mail.google.com")
        try await db.close()
    }

    // MARK: - 17. A11: updateHistoryTitle Refreshes Title & FTS Without Incrementing Visit Count

    func testHistoryUpdateTitleDoesNotIncrementVisitCount() async throws {
        let db = track(try BrowserDatabase(databaseURL: makeDatabaseURL(name: "history-title.sqlite")))
        let engID = BrowserSpace.engineeringID
        let url = "https://example.org/architecture"

        try await db.recordHistoryVisit(
            spaceID: engID,
            url: url,
            title: "Loading Placeholder",
            visitedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try await db.updateHistoryTitle(
            spaceID: engID,
            url: url,
            title: "Sequoia Architecture Guide"
        )

        let recent = try await db.listRecentHistory(spaceID: engID, limit: 10)
        XCTAssertEqual(recent.count, 1)
        XCTAssertEqual(recent.first?.visitCount, 1, "updateHistoryTitle must NOT increment visitCount")
        XCTAssertEqual(recent.first?.title, "Sequoia Architecture Guide")

        let staleHits = try await db.searchHistory(spaceID: engID, query: "Placeholder", limit: 10)
        XCTAssertTrue(staleHits.isEmpty)
        let freshHits = try await db.searchHistory(spaceID: engID, query: "Architecture", limit: 10)
        XCTAssertEqual(freshHits.count, 1)
        XCTAssertEqual(freshHits.first?.visitCount, 1)
        try await db.close()
    }

    // MARK: - 18. A14: v3_saved_tabs_is_pinned Preserves Local & Shared Pinned Tabs

    func testMigrationV3PreservesLocalAndSharedPinnedTabs() async throws {
        let dbURL = makeDatabaseURL(name: "pinned-v3.sqlite")
        let engID = BrowserSpace.engineeringID

        let sharedPin = GlobalPin(id: UUID(), url: "https://swift.org/", title: "Swift", sortOrder: 0)
        let localPinnedTab = SavedTabRecord(
            id: UUID(),
            spaceID: engID,
            pinID: nil,
            isPinned: true,
            title: "Local Pin",
            url: "https://example.org/local-pin",
            sortOrder: 0
        )
        let sharedPinnedTab = SavedTabRecord(
            id: UUID(),
            spaceID: engID,
            pinID: sharedPin.id,
            isPinned: true,
            title: "Swift",
            url: "https://swift.org/",
            sortOrder: 1
        )
        let normalTab = SavedTabRecord(
            id: UUID(),
            spaceID: engID,
            pinID: nil,
            isPinned: false,
            title: "Regular Tab",
            url: "https://example.org/regular",
            sortOrder: 2
        )

        do {
            let db1 = track(try BrowserDatabase(databaseURL: dbURL))
            try await db1.saveSessionSnapshot(
                SessionSnapshot(
                    spaces: BrowserSpace.defaultSeeds,
                    globalPins: [sharedPin],
                    savedTabs: [localPinnedTab, sharedPinnedTab, normalTab],
                    selectedTabBySpace: [engID: localPinnedTab.id],
                    activeSpaceID: engID
                )
            )
            try await db1.closeStorage()
        }

        do {
            let db2 = track(try BrowserDatabase(databaseURL: dbURL))
            let rawRestored = try await db2.loadSessionSnapshot()
            let restored = try XCTUnwrap(rawRestored)

            let restoredLocal = try XCTUnwrap(restored.savedTabs.first { $0.id == localPinnedTab.id })
            XCTAssertTrue(restoredLocal.isPinned, "Local pinned tab must preserve isPinned == true across reopen")
            XCTAssertNil(restoredLocal.pinID)

            let restoredShared = try XCTUnwrap(restored.savedTabs.first { $0.id == sharedPinnedTab.id })
            XCTAssertTrue(restoredShared.isPinned)
            XCTAssertEqual(restoredShared.pinID, sharedPin.id)

            let restoredNormal = try XCTUnwrap(restored.savedTabs.first { $0.id == normalTab.id })
            XCTAssertFalse(restoredNormal.isPinned)
            XCTAssertNil(restoredNormal.pinID)
            try await db2.close()
        }
    }

    // MARK: - 19. A17 & A53: Space-Scoped Bookmark ID Operations Prevent Cross-Space Leakage

    func testSpaceScopedBookmarkIDPreventsCrossSpaceDeletionOrOverwrite() async throws {
        let db = track(try BrowserDatabase(databaseURL: makeDatabaseURL(name: "space-scoped-bm.sqlite")))
        let engID = BrowserSpace.engineeringID
        let designID = BrowserSpace.designID

        let engBookmark = try await db.upsertBookmark(
            BookmarkRecord(
                spaceID: engID,
                title: "Engineering Exclusive",
                url: "https://eng.example.org/secret"
            )
        )
        let engBookmarkID = try XCTUnwrap(engBookmark.id)

        // Attempting to delete Engineering's bookmark using Design's spaceID must be a no-op.
        try await db.deleteBookmark(id: engBookmarkID, spaceID: designID)
        let engAfterWrongDelete = try await db.listBookmarks(spaceID: engID)
        XCTAssertEqual(engAfterWrongDelete.count, 1)
        let engFTSAfterWrongDelete = try await db.searchBookmarks(spaceID: engID, query: "Exclusive", limit: 10)
        XCTAssertEqual(engFTSAfterWrongDelete.count, 1)

        // Attempting to overwrite Engineering's bookmark ID from Design must NOT mutate Engineering's row.
        let designInsert = try await db.upsertBookmark(
            BookmarkRecord(
                id: engBookmarkID,
                spaceID: designID,
                title: "Design Attempt",
                url: "https://design.example.org/other"
            )
        )
        XCTAssertNotEqual(designInsert.id, engBookmarkID)

        let engAfterWrongUpsert = try await db.listBookmarks(spaceID: engID)
        XCTAssertEqual(engAfterWrongUpsert.count, 1)
        XCTAssertEqual(engAfterWrongUpsert.first?.title, "Engineering Exclusive")
        XCTAssertEqual(engAfterWrongUpsert.first?.url, "https://eng.example.org/secret")

        // Deleting with the correct Space ID succeeds cleanly.
        try await db.deleteBookmark(id: engBookmarkID, spaceID: engID)
        let engAfterCorrectDelete = try await db.listBookmarks(spaceID: engID)
        XCTAssertTrue(engAfterCorrectDelete.isEmpty)
        try await db.closeStorage()
    }

    // MARK: - 20. A67 / A70 / A76: Idempotent closeStorage & Clean File Descriptor Release

    func testCloseStorageIdempotencyAndDescriptorReleaseBeforeDirectoryDeletion() async throws {
        // 1. Direct BrowserDatabase idempotent closeStorage() + clean directory unlink.
        let directDir = tempRootURL.appendingPathComponent("direct-close-test", isDirectory: true)
        try FileManager.default.createDirectory(at: directDir, withIntermediateDirectories: true)
        let directDBURL = directDir.appendingPathComponent("sequoia.sqlite", isDirectory: false)

        let db = track(try BrowserDatabase(databaseURL: directDBURL))
        try await db.recordHistoryVisit(
            spaceID: BrowserSpace.engineeringID,
            url: "https://close-test.example.org/direct",
            title: "Direct Close Verification",
            visitedAt: Date()
        )
        let directHits = try await db.searchHistory(spaceID: BrowserSpace.engineeringID, query: "Direct", limit: 5)
        XCTAssertEqual(directHits.count, 1)

        // Calling closeStorage() twice must be strictly idempotent and throw no errors.
        try await db.closeStorage()
        try await db.closeStorage()

        try FileManager.default.removeItem(at: directDir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directDir.path))

        // 2. ManagedBrowserStorage idempotent closeStorage() + clean directory unlink.
        let managedDir = tempRootURL.appendingPathComponent("managed-close-test", isDirectory: true)
        try FileManager.default.createDirectory(at: managedDir, withIntermediateDirectories: true)
        let managedDBURL = managedDir.appendingPathComponent("sequoia.sqlite", isDirectory: false)

        let managed = track(ManagedBrowserStorage(databaseURL: managedDBURL))
        let state = await managed.initializeStorageIfNeeded()
        XCTAssertEqual(state, .ready)
        try await managed.recordHistoryVisit(
            spaceID: BrowserSpace.engineeringID,
            url: "https://close-test.example.org/managed",
            title: "Managed Close Verification",
            visitedAt: Date()
        )

        try await managed.closeStorage()
        try await managed.closeStorage()

        // Subsequent operations after explicit closeStorage() must throw unavailable, not silently reopen.
        do {
            _ = try await managed.listRecentHistory(spaceID: BrowserSpace.engineeringID, limit: 5)
            XCTFail("Expected StorageRuntimeError.unavailable after closeStorage()")
        } catch let error as StorageRuntimeError {
            if case .unavailable = error {
                // Expected.
            } else {
                XCTFail("Unexpected StorageRuntimeError: \(error)")
            }
        }

        try FileManager.default.removeItem(at: managedDir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: managedDir.path))

        // 3. Concurrent closeStorage() racing with initializeStorageIfNeeded() leaves zero open handles.
        let raceDir = tempRootURL.appendingPathComponent("race-close-test", isDirectory: true)
        try FileManager.default.createDirectory(at: raceDir, withIntermediateDirectories: true)
        let raceDBURL = raceDir.appendingPathComponent("sequoia.sqlite", isDirectory: false)
        let racingManaged = track(ManagedBrowserStorage(databaseURL: raceDBURL))

        async let initResult = racingManaged.initializeStorageIfNeeded()
        async let closeResult: Void = racingManaged.closeStorage()
        _ = await initResult
        try await closeResult
        try await racingManaged.closeStorage()

        try FileManager.default.removeItem(at: raceDir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: raceDir.path))
    }

    // MARK: - 21. A66: clearSpaceData Preserves global_pins & Unaffected Spaces

    func testClearSpaceDataPreservesGlobalPinsAndOtherSpacesSavedTabs() async throws {
        let db = track(try BrowserDatabase(databaseURL: makeDatabaseURL(name: "clear-space-pins.sqlite")))
        let engID = BrowserSpace.engineeringID
        let designID = BrowserSpace.designID
        let readingID = BrowserSpace.readingID

        let sharedPin1 = GlobalPin(id: UUID(), url: "https://swift.org/", title: "Swift", sortOrder: 0)
        let sharedPin2 = GlobalPin(id: UUID(), url: "https://webkit.org/", title: "WebKit", sortOrder: 1)

        let engPinTab = SavedTabRecord(
            id: UUID(),
            spaceID: engID,
            pinID: sharedPin1.id,
            isPinned: true,
            title: "Swift",
            url: "https://swift.org/",
            sortOrder: 0
        )
        let engNormalTab = SavedTabRecord(
            id: UUID(),
            spaceID: engID,
            isPinned: false,
            title: "Engineering Spec",
            url: "https://eng.example.org/spec",
            sortOrder: 1
        )
        let designPinTab = SavedTabRecord(
            id: UUID(),
            spaceID: designID,
            pinID: sharedPin1.id,
            isPinned: true,
            title: "Swift",
            url: "https://swift.org/",
            sortOrder: 0
        )
        let designNormalTab = SavedTabRecord(
            id: UUID(),
            spaceID: designID,
            isPinned: false,
            title: "Design Mockup",
            url: "https://design.example.org/mock",
            sortOrder: 1
        )
        let readingPinTab = SavedTabRecord(
            id: UUID(),
            spaceID: readingID,
            pinID: sharedPin2.id,
            isPinned: true,
            title: "WebKit",
            url: "https://webkit.org/",
            sortOrder: 0
        )

        try await db.saveSessionSnapshot(
            SessionSnapshot(
                spaces: BrowserSpace.defaultSeeds,
                globalPins: [sharedPin1, sharedPin2],
                savedTabs: [engPinTab, engNormalTab, designPinTab, designNormalTab, readingPinTab],
                selectedTabBySpace: [
                    engID: engNormalTab.id,
                    designID: designNormalTab.id,
                    readingID: readingPinTab.id,
                ],
                activeSpaceID: engID
            )
        )

        try await db.recordHistoryVisit(spaceID: engID, url: "https://eng.example.org/h", title: "Eng History", visitedAt: Date())
        try await db.recordHistoryVisit(spaceID: designID, url: "https://design.example.org/h", title: "Design History", visitedAt: Date())
        _ = try await db.upsertBookmark(BookmarkRecord(spaceID: engID, title: "Eng BM", url: "https://eng.example.org/bm"))
        _ = try await db.upsertBookmark(BookmarkRecord(spaceID: designID, title: "Design BM", url: "https://design.example.org/bm"))
        try await db.upsertDownload(DownloadRecord(spaceID: engID, filename: "eng.zip", state: .completed))
        try await db.upsertDownload(DownloadRecord(spaceID: designID, filename: "design.zip", state: .completed))

        // Full-scope clearSpaceData on Design MUST NOT touch global_pins or Engineering/Reading tabs & pins.
        let fullScope = DataClearingScope(
            clearHistory: true,
            clearSiteData: true,
            clearDownloads: true,
            clearBookmarksAndFavorites: true,
            clearSavedTabsAndPins: true
        )
        try await db.clearSpaceData(spaceID: designID, scope: fullScope)

        let designHistory = try await db.listRecentHistory(spaceID: designID, limit: 10)
        let designBookmarks = try await db.listBookmarks(spaceID: designID)
        let designDownloads = try await db.listDownloads(spaceID: designID)
        XCTAssertTrue(designHistory.isEmpty)
        XCTAssertTrue(designBookmarks.isEmpty)
        XCTAssertTrue(designDownloads.isEmpty)

        let engHistory = try await db.listRecentHistory(spaceID: engID, limit: 10)
        let engBookmarks = try await db.listBookmarks(spaceID: engID)
        let engDownloads = try await db.listDownloads(spaceID: engID)
        XCTAssertEqual(engHistory.count, 1)
        XCTAssertEqual(engBookmarks.count, 1)
        XCTAssertEqual(engDownloads.count, 1)

        let rawSnapshotAfterDesignClear = try await db.loadSessionSnapshot()
        let snapshotAfterDesignClear = try XCTUnwrap(rawSnapshotAfterDesignClear)
        XCTAssertEqual(
            snapshotAfterDesignClear.globalPins,
            [sharedPin1, sharedPin2],
            "clearSpaceData must NEVER delete shared global_pins"
        )
        XCTAssertTrue(
            snapshotAfterDesignClear.savedTabs.filter { $0.spaceID == designID }.isEmpty,
            "Design saved_tabs must be cleared"
        )
        XCTAssertNil(snapshotAfterDesignClear.selectedTabBySpace[designID])
        XCTAssertEqual(
            Set(snapshotAfterDesignClear.savedTabs.filter { $0.spaceID == engID }.map(\.id)),
            Set([engPinTab.id, engNormalTab.id])
        )
        XCTAssertEqual(
            snapshotAfterDesignClear.savedTabs.filter { $0.spaceID == readingID }.map(\.id),
            [readingPinTab.id]
        )
        XCTAssertEqual(snapshotAfterDesignClear.selectedTabBySpace[engID], engNormalTab.id)
        XCTAssertEqual(snapshotAfterDesignClear.selectedTabBySpace[readingID], readingPinTab.id)

        // Default clearAllNormalData (clearSavedTabsAndPins == false) MUST still preserve global_pins.
        try await db.clearAllNormalData(scope: DataClearingScope())
        let rawSnapshotAfterDefaultAllClear = try await db.loadSessionSnapshot()
        let snapshotAfterDefaultAllClear = try XCTUnwrap(rawSnapshotAfterDefaultAllClear)
        XCTAssertEqual(snapshotAfterDefaultAllClear.globalPins, [sharedPin1, sharedPin2])

        // Full clearAllNormalData (clearSavedTabsAndPins == true) clears global_pins and session_state.
        try await db.clearAllNormalData(scope: fullScope)
        let snapshotAfterFullAllClear = try await db.loadSessionSnapshot()
        XCTAssertNil(snapshotAfterFullAllClear)
        try await db.closeStorage()
    }

    // MARK: - 22. A77: Disposable-Space Session Snapshots Prune Unused Production Seed Rows

    func testSaveSessionSnapshotWithDisposableSpacesPrunesUnusedProductionSeeds() async throws {
        let dbURL = makeDatabaseURL(name: "disposable-spaces-a77.sqlite")
        let disposableSpaces = BrowserSpace.makeDisposableTestSeeds()
        XCTAssertEqual(disposableSpaces.count, 3)
        XCTAssertTrue(Set(disposableSpaces.map(\.id)).isDisjoint(with: BrowserSpace.productionSeedIDs))

        let firstSpace = disposableSpaces[0]
        let tab = SavedTabRecord(
            id: UUID(),
            spaceID: firstSpace.id,
            title: "Disposable Test Page",
            url: "https://example.org/disposable",
            sortOrder: 0
        )

        let snapshot = SessionSnapshot(
            spaces: disposableSpaces,
            globalPins: [],
            savedTabs: [tab],
            selectedTabBySpace: [firstSpace.id: tab.id],
            activeSpaceID: firstSpace.id
        )

        do {
            let db1 = track(try BrowserDatabase(databaseURL: dbURL))
            try await db1.saveSessionSnapshot(snapshot)

            let rawLoaded = try await db1.loadSessionSnapshot()
            let loaded = try XCTUnwrap(rawLoaded)
            XCTAssertEqual(loaded.spaces, disposableSpaces)
            XCTAssertTrue(
                Set(loaded.spaces.map(\.id)).isDisjoint(with: BrowserSpace.productionSeedIDs),
                "A77: Unused v1_initial_schema production seed UUIDs must not leak into disposable-Space snapshots"
            )
            try await db1.closeStorage()
        }

        // Reopen and confirm zero production seed UUIDs persist on disk.
        do {
            let db2 = track(try BrowserDatabase(databaseURL: dbURL))
            let rawReopened = try await db2.loadSessionSnapshot()
            let reopened = try XCTUnwrap(rawReopened)
            XCTAssertEqual(reopened.spaces.count, 3)
            XCTAssertEqual(reopened.spaces, disposableSpaces)
            XCTAssertTrue(Set(reopened.spaces.map(\.id)).isDisjoint(with: BrowserSpace.productionSeedIDs))

            // Non-empty spaces NOT in a partial snapshot must still be preserved (zero accidental data loss).
            let secondSpace = disposableSpaces[1]
            try await db2.recordHistoryVisit(
                spaceID: secondSpace.id,
                url: "https://example.org/keep-me",
                title: "Keep Non-Empty Space",
                visitedAt: Date()
            )
            let partialSnapshot = SessionSnapshot(
                spaces: [firstSpace],
                globalPins: [],
                savedTabs: [tab],
                selectedTabBySpace: [firstSpace.id: tab.id],
                activeSpaceID: firstSpace.id
            )
            try await db2.saveSessionSnapshot(partialSnapshot)

            let rawAfterPartial = try await db2.loadSessionSnapshot()
            let afterPartial = try XCTUnwrap(rawAfterPartial)
            let remainingIDs = Set(afterPartial.spaces.map(\.id))
            XCTAssertTrue(remainingIDs.contains(firstSpace.id))
            XCTAssertTrue(
                remainingIDs.contains(secondSpace.id),
                "Non-empty Space with history data must never be pruned"
            )
            XCTAssertFalse(
                remainingIDs.contains(disposableSpaces[2].id),
                "Unused empty Space not in snapshot should be pruned cleanly"
            )
            try await db2.closeStorage()
        }
    }

    // MARK: - 23. A85: PreferencesStore Isolated Profile Mode Stays Strictly Inside Temporary Directory

    func testPreferencesStoreIsolatedProfileUsesTemporaryDirectoryAndCleansUp() throws {
        let sessionID = UUID()
        let isolatedRuntime = RuntimeEnvironment(
            mode: .isolatedProfile(sessionID: sessionID),
            identity: .expected
        )
        XCTAssertTrue(isolatedRuntime.isDisposableProfile)
        XCTAssertFalse(isolatedRuntime.isRunningTests)

        let expectedFileURL = try XCTUnwrap(isolatedRuntime.preferencesFileURL())
        let tempRoot = FileManager.default.temporaryDirectory.standardizedFileURL.path
        XCTAssertTrue(
            expectedFileURL.standardizedFileURL.path.hasPrefix(tempRoot),
            "A85: .isolatedProfile preferences must reside strictly inside temporaryDirectory"
        )
        XCTAssertTrue(
            expectedFileURL.path.contains("SequoiaDisposableProfiles"),
            "A85: .isolatedProfile preferences should use SequoiaDisposableProfiles subdirectory"
        )

        let baselineStandardData = UserDefaults.standard.data(forKey: PreferencesStore.settingsKey)
        let containerPreferencesDir = FileManager.default
            .urls(for: .libraryDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("Preferences", isDirectory: true)
        let suiteName = try XCTUnwrap(isolatedRuntime.userDefaultsSuiteName)
        let forbiddenPlistURL = containerPreferencesDir?
            .appendingPathComponent("\(suiteName).plist", isDirectory: false)

        let store = PreferencesStore(runtime: isolatedRuntime)
        activePreferencesStores.append(store)

        XCTAssertTrue(store.isIsolated)
        XCTAssertEqual(store.fileURL, expectedFileURL)
        XCTAssertEqual(store.suiteName, suiteName)

        var settings = BrowserSettings.default
        settings.tabArchitecture = .classicTop
        settings.paletteID = .emerald
        settings.vibrancyID = .solidMinimal
        store.saveSettings(settings)

        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedFileURL.path))
        let reloadedStore = PreferencesStore(runtime: isolatedRuntime)
        XCTAssertEqual(reloadedStore.loadSettings(), settings)

        XCTAssertEqual(
            UserDefaults.standard.data(forKey: PreferencesStore.settingsKey),
            baselineStandardData,
            "A85: .isolatedProfile must NEVER touch UserDefaults.standard"
        )
        if let forbiddenPlistURL {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: forbiddenPlistURL.path),
                "A85: .isolatedProfile must NEVER write a .plist into container Preferences/"
            )
        }

        let sessionDir = expectedFileURL.deletingLastPathComponent()
        store.removeIsolatedSuite()
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedFileURL.path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: sessionDir.path),
            "A85: removeIsolatedSuite must prune the empty disposable session directory"
        )
        XCTAssertEqual(store.loadSettings(), .default)
    }

    // MARK: - 24. A84: ManagedBrowserStorage Propagates Close Errors & Recovers Cleanly via Retry

    func testManagedBrowserStoragePropagatesCloseErrorAndRecoversViaRetry() async throws {
        struct SimulatedCloseFailure: Error, Equatable {}

        let isolatedDir = tempRootURL.appendingPathComponent("a84-close-retry", isDirectory: true)
        try FileManager.default.createDirectory(at: isolatedDir, withIntermediateDirectories: true)
        let dbURL = isolatedDir.appendingPathComponent("sequoia.sqlite", isDirectory: false)

        let closeAttemptCounter = OSAllocatedUnfairLock(initialState: 0)
        let managed = track(
            ManagedBrowserStorage(databaseURL: dbURL) { db in
                let attempt = closeAttemptCounter.withLock { count -> Int in
                    count += 1
                    return count
                }
                if attempt == 1 {
                    throw SimulatedCloseFailure()
                }
                try await db.closeStorage()
            }
        )

        let initialState = await managed.initializeStorageIfNeeded()
        XCTAssertEqual(initialState, .ready)
        try await managed.recordHistoryVisit(
            spaceID: BrowserSpace.engineeringID,
            url: "https://a84.example.org/before-close",
            title: "Before Failed Close",
            visitedAt: Date()
        )

        // Attempt 1: closeStorage() MUST propagate the real thrown error (never silently swallow it).
        do {
            try await managed.closeStorage()
            XCTFail("A84: Expected SimulatedCloseFailure to propagate from closeStorage()")
        } catch is SimulatedCloseFailure {
            // Expected propagation.
        }

        // Recovery: retryStorageInitialization() advances lifecycleGeneration, closes prior handle
        // cleanly (attempt 2), clears isClosed, and re-establishes a healthy .ready pool!
        let retriedState = await managed.retryStorageInitialization()
        XCTAssertEqual(retriedState, .ready)
        XCTAssertTrue(retriedState.isPersistent)

        try await managed.recordHistoryVisit(
            spaceID: BrowserSpace.engineeringID,
            url: "https://a84.example.org/after-retry",
            title: "After Retry Recovery",
            visitedAt: Date()
        )
        let hits = try await managed.searchHistory(
            spaceID: BrowserSpace.engineeringID,
            query: "Recovery",
            limit: 5
        )
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.url, "https://a84.example.org/after-retry")

        // Final close succeeds cleanly (attempt 3) and allows clean directory deletion.
        try await managed.closeStorage()
        let totalCloseAttempts = closeAttemptCounter.withLock { $0 }
        XCTAssertEqual(totalCloseAttempts, 3)

        try FileManager.default.removeItem(at: isolatedDir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: isolatedDir.path))
    }

    // MARK: - 25. Phase 4: v4 Migration, Site Exceptions CRUD, Isolation & Scoped Clearing

    func testV4MigrationSiteExceptionsCRUDIsolationAndScopedClearing() async throws {
        let dbURL = makeDatabaseURL(name: "phase4-site-exceptions.sqlite")
        let engID = BrowserSpace.engineeringID
        let designID = BrowserSpace.designID

        do {
            let db = track(try BrowserDatabase(databaseURL: dbURL))

            // Verify v4 table and index exist.
            let tableExists: Int? = try await db.executeTestRead { rawDB in
                try Int.fetchOne(
                    rawDB,
                    sql: "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'site_exceptions'"
                )
            }
            let indexExists: Int? = try await db.executeTestRead { rawDB in
                try Int.fetchOne(
                    rawDB,
                    sql: "SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = 'idx_site_exceptions_space'"
                )
            }
            XCTAssertEqual(tableExists, 1)
            XCTAssertEqual(indexExists, 1)

            // Upsert with mixed case + trailing dot normalizes host cleanly.
            let engExceptionA = SiteProtectionException(
                spaceID: engID,
                host: "Example.ORG.",
                isProtectionDisabled: true,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_100)
            )
            let engExceptionB = SiteProtectionException(
                spaceID: engID,
                host: "docs.swift.org",
                isProtectionDisabled: true,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_200)
            )
            let designException = SiteProtectionException(
                spaceID: designID,
                host: "example.org",
                isProtectionDisabled: true,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_300)
            )

            try await db.upsertSiteException(engExceptionA)
            try await db.upsertSiteException(engExceptionB)
            try await db.upsertSiteException(designException)

            // Update existing exception in place (ON CONFLICT(spaceId, host)).
            let updatedEngA = SiteProtectionException(
                spaceID: engID,
                host: "example.org",
                isProtectionDisabled: false,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_400)
            )
            try await db.upsertSiteException(updatedEngA)

            let engList = try await db.listSiteExceptions(spaceID: engID)
            XCTAssertEqual(engList.map(\.host), ["docs.swift.org", "example.org"])
            XCTAssertEqual(engList.first(where: { $0.host == "example.org" })?.isProtectionDisabled, false)

            // Space isolation: Design Space exception remains untouched.
            let designList = try await db.listSiteExceptions(spaceID: designID)
            XCTAssertEqual(designList.map(\.host), ["example.org"])
            XCTAssertEqual(designList.first?.isProtectionDisabled, true)

            // Invalid/empty host is rejected.
            do {
                try await db.upsertSiteException(
                    SiteProtectionException(spaceID: engID, host: "   ", isProtectionDisabled: true)
                )
                XCTFail("Expected invalid host to throw BrowserDatabaseError.invalidRecord")
            } catch let error as BrowserDatabaseError {
                XCTAssertEqual(error.failureKind, .migrationOrSchemaFailure)
            }

            // Unknown/private UUID cannot bypass foreign keys into site_exceptions.
            do {
                try await db.upsertSiteException(
                    SiteProtectionException(spaceID: UUID(), host: "private.example.org", isProtectionDisabled: true)
                )
                XCTFail("Expected foreign key constraint failure for unknown/private Space UUID")
            } catch {
                // Expected SQLite foreign key violation.
            }

            // Delete single host strictly scoped to spaceID.
            try await db.deleteSiteException(spaceID: engID, host: "EXAMPLE.ORG.")
            let engAfterDelete = try await db.listSiteExceptions(spaceID: engID)
            XCTAssertEqual(engAfterDelete.map(\.host), ["docs.swift.org"])
            let designAfterEngDelete = try await db.listSiteExceptions(spaceID: designID)
            XCTAssertEqual(designAfterEngDelete.map(\.host), ["example.org"])

            // clearSpaceData with clearSiteExceptions == false preserves exceptions.
            try await db.clearSpaceData(
                spaceID: engID,
                scope: DataClearingScope(
                    clearHistory: true,
                    clearSiteData: false,
                    clearDownloads: false,
                    clearBookmarksAndFavorites: false,
                    clearSavedTabsAndPins: false,
                    clearSiteExceptions: false
                )
            )
            let engPreserved = try await db.listSiteExceptions(spaceID: engID)
            XCTAssertEqual(engPreserved.map(\.host), ["docs.swift.org"])

            // clearSpaceData with clearSiteExceptions == true clears ONLY that Space's exceptions.
            try await db.clearSpaceData(
                spaceID: engID,
                scope: DataClearingScope(
                    clearHistory: false,
                    clearSiteData: false,
                    clearDownloads: false,
                    clearBookmarksAndFavorites: false,
                    clearSavedTabsAndPins: false,
                    clearSiteExceptions: true
                )
            )
            let engCleared = try await db.listSiteExceptions(spaceID: engID)
            XCTAssertTrue(engCleared.isEmpty)
            let designStillPresent = try await db.listSiteExceptions(spaceID: designID)
            XCTAssertEqual(designStillPresent.map(\.host), ["example.org"])

            try await db.closeStorage()
        }

        // Reopen and verify Design Space exception survived reopen, then clearAllNormalData clears it.
        do {
            let db2 = track(try BrowserDatabase(databaseURL: dbURL))
            let reopenedDesign = try await db2.listSiteExceptions(spaceID: designID)
            XCTAssertEqual(reopenedDesign.map(\.host), ["example.org"])

            try await db2.clearAllNormalData(
                scope: DataClearingScope(
                    clearHistory: false,
                    clearSiteData: false,
                    clearDownloads: false,
                    clearBookmarksAndFavorites: false,
                    clearSavedTabsAndPins: false,
                    clearSiteExceptions: true
                )
            )
            let designAfterAllClear = try await db2.listSiteExceptions(spaceID: designID)
            XCTAssertTrue(designAfterAllClear.isEmpty)
            try await db2.closeStorage()
        }
    }

    // MARK: - 26. Phase 4: Upsert Space Creates, Renames & Persists Across Reopen

    func testUpsertSpaceCreatesRenamesAndPersistsAcrossReopen() async throws {
        let dbURL = makeDatabaseURL(name: "phase4-upsert-space.sqlite")
        let customSpaceID = UUID()
        let createdSpace = BrowserSpace(
            id: customSpaceID,
            name: "Research",
            dotColorHexDark: "#22D3EE",
            dotColorHexLight: "#0891B2",
            sortOrder: 3
        )
        let renamedSpace = BrowserSpace(
            id: customSpaceID,
            name: "Deep Research",
            dotColorHexDark: "#FB7185",
            dotColorHexLight: "#E11D48",
            sortOrder: 4
        )

        do {
            let db1 = track(try BrowserDatabase(databaseURL: dbURL))
            try await db1.upsertSpace(createdSpace)

            // Reject blank Space names.
            do {
                try await db1.upsertSpace(
                    BrowserSpace(
                        id: UUID(),
                        name: "   ",
                        dotColorHexDark: "#FFFFFF",
                        dotColorHexLight: "#000000",
                        sortOrder: 5
                    )
                )
                XCTFail("Expected empty Space name to throw")
            } catch let error as BrowserDatabaseError {
                XCTAssertEqual(error.failureKind, .migrationOrSchemaFailure)
            }

            // Rename & update color preset in place.
            try await db1.upsertSpace(renamedSpace)
            try await db1.upsertSiteException(
                SiteProtectionException(spaceID: customSpaceID, host: "research.example.org")
            )

            let customTab = SavedTabRecord(
                id: UUID(),
                spaceID: customSpaceID,
                title: "Research Start",
                url: nil,
                sortOrder: 0
            )
            let snapshot = SessionSnapshot(
                spaces: BrowserSpace.defaultSeeds + [renamedSpace],
                globalPins: [],
                savedTabs: [customTab],
                selectedTabBySpace: [customSpaceID: customTab.id],
                activeSpaceID: customSpaceID
            )
            try await db1.saveSessionSnapshot(snapshot)
            try await db1.closeStorage()
        }

        do {
            let db2 = track(try BrowserDatabase(databaseURL: dbURL))
            let rawLoaded = try await db2.loadSessionSnapshot()
            let loaded = try XCTUnwrap(rawLoaded)
            XCTAssertEqual(loaded.activeSpaceID, customSpaceID)
            let restoredCustom = try XCTUnwrap(loaded.spaces.first(where: { $0.id == customSpaceID }))
            XCTAssertEqual(restoredCustom, renamedSpace)

            let restoredExceptions = try await db2.listSiteExceptions(spaceID: customSpaceID)
            XCTAssertEqual(restoredExceptions.map(\.host), ["research.example.org"])
            try await db2.closeStorage()
        }
    }

    // MARK: - 27. Phase 4: Atomic Space Deletion, FTS Cleanup, Global Pin Preservation & Last-Space Guard

    func testDeleteSpaceCleansFTSBeforeCascadePreservesOtherSpacesAndGlobalPinsAndRefusesLastSpace() async throws {
        let dbURL = makeDatabaseURL(name: "phase4-delete-space.sqlite")
        let managed = track(ManagedBrowserStorage(databaseURL: dbURL))
        let initState = await managed.initializeStorageIfNeeded()
        XCTAssertEqual(initState, .ready)

        let engID = BrowserSpace.engineeringID
        let designID = BrowserSpace.designID
        let readingID = BrowserSpace.readingID

        let sharedPin = GlobalPin(id: UUID(), url: "https://webkit.org/", title: "WebKit", sortOrder: 0)
        let engTab = SavedTabRecord(
            id: UUID(),
            spaceID: engID,
            pinID: sharedPin.id,
            title: "WebKit",
            url: sharedPin.url,
            sortOrder: 0
        )
        let designTab = SavedTabRecord(
            id: UUID(),
            spaceID: designID,
            pinID: sharedPin.id,
            title: "WebKit",
            url: sharedPin.url,
            sortOrder: 0
        )
        let readingTab = SavedTabRecord(
            id: UUID(),
            spaceID: readingID,
            title: "Start Page",
            url: nil,
            sortOrder: 0
        )

        try await managed.saveSessionSnapshot(
            SessionSnapshot(
                spaces: BrowserSpace.defaultSeeds,
                globalPins: [sharedPin],
                savedTabs: [engTab, designTab, readingTab],
                selectedTabBySpace: [
                    engID: engTab.id,
                    designID: designTab.id,
                    readingID: readingTab.id,
                ],
                activeSpaceID: designID
            )
        )

        // Populate Design Space with history, bookmarks, downloads, and site exceptions.
        try await managed.recordHistoryVisit(
            spaceID: designID,
            url: "https://design.example.org/grid",
            title: "Design Zephyr Grid",
            visitedAt: Date()
        )
        _ = try await managed.upsertBookmark(
            BookmarkRecord(
                spaceID: designID,
                title: "Design Zephyr Tokens",
                url: "https://design.example.org/tokens"
            )
        )
        try await managed.upsertDownload(
            DownloadRecord(
                spaceID: designID,
                filename: "design-kit.zip",
                sourceOrigin: "https://design.example.org",
                state: .completed
            )
        )
        try await managed.upsertSiteException(
            SiteProtectionException(spaceID: designID, host: "design.example.org")
        )

        // Populate Engineering Space with surviving records.
        try await managed.recordHistoryVisit(
            spaceID: engID,
            url: "https://eng.example.org/compiler",
            title: "Engineering Compiler Notes",
            visitedAt: Date()
        )
        _ = try await managed.upsertBookmark(
            BookmarkRecord(
                spaceID: engID,
                title: "Engineering Swift Spec",
                url: "https://eng.example.org/swift"
            )
        )
        try await managed.upsertSiteException(
            SiteProtectionException(spaceID: engID, host: "eng.example.org")
        )

        // Verify accurate spaceDataCounts before deletion.
        let designCounts = try await managed.spaceDataCounts(spaceID: designID)
        XCTAssertEqual(designCounts.bookmarkCount, 1)
        XCTAssertEqual(designCounts.historyCount, 1)
        XCTAssertEqual(designCounts.downloadCount, 1)
        XCTAssertEqual(designCounts.exceptionCount, 1)

        // Delete active Design Space with fallbackActiveSpaceID = Engineering.
        try await managed.deleteSpace(spaceID: designID, fallbackActiveSpaceID: engID)

        // Design Space data and FTS entries must be completely removed.
        let designCountsAfter = try await managed.spaceDataCounts(spaceID: designID)
        XCTAssertEqual(designCountsAfter.bookmarkCount, 0)
        XCTAssertEqual(designCountsAfter.historyCount, 0)
        XCTAssertEqual(designCountsAfter.downloadCount, 0)
        XCTAssertEqual(designCountsAfter.exceptionCount, 0)
        let deletedDesignHistory = try await managed.searchHistory(spaceID: designID, query: "Zephyr", limit: 10)
        let deletedDesignBookmarks = try await managed.searchBookmarks(spaceID: designID, query: "Zephyr", limit: 10)
        XCTAssertTrue(deletedDesignHistory.isEmpty)
        XCTAssertTrue(deletedDesignBookmarks.isEmpty)

        // Session state migrated to fallbackActiveSpaceID and global_pins + Engineering data remain intact.
        let rawSnapshotAfterDelete = try await managed.loadSessionSnapshot()
        let snapshotAfterDelete = try XCTUnwrap(rawSnapshotAfterDelete)
        XCTAssertEqual(snapshotAfterDelete.activeSpaceID, engID)
        XCTAssertEqual(snapshotAfterDelete.globalPins, [sharedPin])
        XCTAssertFalse(snapshotAfterDelete.spaces.contains(where: { $0.id == designID }))
        XCTAssertEqual(snapshotAfterDelete.spaces.count, 2)
        XCTAssertTrue(snapshotAfterDelete.savedTabs.contains(where: { $0.id == engTab.id }))
        XCTAssertFalse(snapshotAfterDelete.savedTabs.contains(where: { $0.spaceID == designID }))

        let survivingEngHistory = try await managed.searchHistory(spaceID: engID, query: "Compiler", limit: 10)
        let survivingEngBookmarks = try await managed.searchBookmarks(spaceID: engID, query: "Swift", limit: 10)
        let survivingEngExceptions = try await managed.listSiteExceptions(spaceID: engID)
        XCTAssertEqual(survivingEngHistory.count, 1)
        XCTAssertEqual(survivingEngBookmarks.count, 1)
        XCTAssertEqual(survivingEngExceptions.map(\.host), ["eng.example.org"])

        // Delete Reading Space so only Engineering Space remains.
        try await managed.deleteSpace(spaceID: readingID, fallbackActiveSpaceID: engID)

        // Attempting to delete the last remaining Space MUST throw invalidRecord.
        do {
            try await managed.deleteSpace(spaceID: engID, fallbackActiveSpaceID: engID)
            XCTFail("Deleting the last remaining Space must throw BrowserDatabaseError.invalidRecord")
        } catch let error as BrowserDatabaseError {
            XCTAssertEqual(error, .invalidRecord("Cannot delete the last remaining Space."))
        }

        // Verify FTS counts directly on reopened DB match surviving Engineering rows (1 history, 1 bookmark) with zero orphan FTS rows.
        try await managed.closeStorage()

        let verifyDB = track(try BrowserDatabase(databaseURL: dbURL))
        let finalFTSCounts = try await verifyDB.ftsRowCounts()
        XCTAssertEqual(finalFTSCounts.history, 1, "Zero stale history_fts rows may remain after Space deletion")
        XCTAssertEqual(finalFTSCounts.bookmarks, 1, "Zero stale bookmark_fts rows may remain after Space deletion")
        try await verifyDB.closeStorage()
    }
}
