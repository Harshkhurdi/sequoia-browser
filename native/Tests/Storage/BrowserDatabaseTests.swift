import Foundation
import GRDB
import XCTest
@testable import SequoiaBrowser

final class BrowserDatabaseTests: XCTestCase {
    private var tempRootURL: URL!
    private var activePreferencesStores: [PreferencesStore] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        let uniqueDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SequoiaStorageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: uniqueDir, withIntermediateDirectories: true)
        tempRootURL = uniqueDir
        activePreferencesStores = []
    }

    override func tearDownWithError() throws {
        for store in activePreferencesStores {
            store.removeIsolatedSuite()
        }
        activePreferencesStores = []

        if let tempRootURL, FileManager.default.fileExists(atPath: tempRootURL.path) {
            try? FileManager.default.removeItem(at: tempRootURL)
        }
        tempRootURL = nil
        try super.tearDownWithError()
    }

    private func makeDatabaseURL(name: String = "sequoia.sqlite") -> URL {
        tempRootURL.appendingPathComponent(name, isDirectory: false)
    }

    // MARK: - 1. WAL Mode & Foreign Keys

    func testWALModeAndForeignKeysEnabledOnReadAndWriteConnections() async throws {
        let dbURL = makeDatabaseURL()
        let db = try BrowserDatabase(databaseURL: dbURL)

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
        let db = try BrowserDatabase(
            databaseURL: dbURL,
            migrator: BrowserDatabase.makeSchemaOnlyMigrator()
        )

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
        let db = try BrowserDatabase(databaseURL: makeDatabaseURL())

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

        // DELETE bookmark by id -> zero stale FTS rows
        try await db.deleteBookmark(id: bookmarkID)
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
        let db = try BrowserDatabase(databaseURL: makeDatabaseURL())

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
        let db = try BrowserDatabase(databaseURL: makeDatabaseURL())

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
        let db = try BrowserDatabase(databaseURL: makeDatabaseURL())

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

        let recoveredDB = try BrowserDatabase.openOrRecover(at: dbURL)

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
        let tempRecoveredDB = try BrowserDatabase.openOrRecover(
            at: tempTestURL,
            preferTemporaryFallback: true
        )

        let rawTempNotice = await tempRecoveredDB.recoveryNotice
        let tempNotice = try XCTUnwrap(rawTempNotice)
        XCTAssertTrue(tempNotice.usingTemporarySession)
        XCTAssertEqual(try Data(contentsOf: tempNotice.corruptBackupURL), corruptBytes)
        try await tempRecoveredDB.close()

        // Regression test: valid `.sqlite` database paired with a corrupt `-wal` sidecar must
        // preserve both files untouched before SQLite ever opens or unlinks `-wal`.
        let validDBWithCorruptWALURL = makeDatabaseURL(name: "valid-db-corrupt-wal.sqlite")
        do {
            let cleanDB = try BrowserDatabase(databaseURL: validDBWithCorruptWALURL)
            try await cleanDB.recordHistoryVisit(
                spaceID: BrowserSpace.engineeringID,
                url: "https://pre-crash.example.org/",
                title: "Pre-Crash Entry",
                visitedAt: Date()
            )
            try await cleanDB.close()
        }
        let originalValidDBBytes = try Data(contentsOf: validDBWithCorruptWALURL)
        let badWALURL = URL(fileURLWithPath: validDBWithCorruptWALURL.path + "-wal")
        let badWALBytes = Data("CORRUPT-WAL-HEADER-BYTES-SHOULD-BE-PRESERVED-UNTOUCHED".utf8)
        try badWALBytes.write(to: badWALURL)

        let recoveredFromBadWAL = try BrowserDatabase.openOrRecover(at: validDBWithCorruptWALURL)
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
            let db1 = try BrowserDatabase(databaseURL: dbURL)
            let emptySnapshot = try await db1.loadSessionSnapshot()
            XCTAssertNil(emptySnapshot, "Fresh database without saved session must return nil")

            try await db1.saveSessionSnapshot(initialSnapshot)

            var slots = FavoriteSlot.emptySlots(for: engID, count: 6)
            slots[0] = FavoriteSlot(slotIndex: 0, spaceID: engID, title: "Swift Docs", url: "https://docs.swift.org/")
            slots[2] = FavoriteSlot(slotIndex: 2, spaceID: engID, title: "WebKit Blog", url: "https://webkit.org/blog/")
            try await db1.saveStartFavorites(spaceID: engID, slots: slots)

            try await db1.close()
        }

        // Second open (relaunch): verify full session restoration and start favorites.
        do {
            let db2 = try BrowserDatabase(databaseURL: dbURL)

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
        let db = try BrowserDatabase(databaseURL: makeDatabaseURL())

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
        // Isolated PreferencesStore using hostedTest runtime
        let sessionID = UUID()
        let testRuntime = RuntimeEnvironment(
            mode: .hostedTest(sessionID: sessionID),
            identity: .expected
        )
        let store = PreferencesStore(runtime: testRuntime)
        activePreferencesStores.append(store)

        XCTAssertEqual(store.suiteName, "local.sequoia.browser.tests.\(sessionID.uuidString)")
        XCTAssertEqual(store.loadSettings(), .default)

        var customSettings = BrowserSettings.default
        customSettings.tabArchitecture = .compactTop
        customSettings.preferredTopLayout = .classicTop
        customSettings.paletteID = .obsidianCyan
        customSettings.vibrancyID = .thin
        customSettings.cornerRadiusID = .soft
        customSettings.searchProvider = SearchProviderConfig(engine: .brave)
        store.saveSettings(customSettings)

        XCTAssertEqual(store.loadSettings(), customSettings)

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

        // Download filename sanitization
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("../../evil.txt"), "evil.txt")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("C:\\Windows\\System32\\bad.exe"), "bad.exe")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("folder:nested/report.pdf"), "report.pdf")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("..."), "download")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("   "), "download")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename(".hidden-file"), "hidden-file")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("invoice\u{202E}fdp.exe"), "invoicefdp.exe")
        XCTAssertEqual(PrivacyBoundary.sanitizeDownloadFilename("safe\0name.txt"), "safename.txt")

        let longFilename = String(repeating: "a", count: 260) + ".pdf"
        let sanitizedLong = PrivacyBoundary.sanitizeDownloadFilename(longFilename)
        XCTAssertLessThanOrEqual(sanitizedLong.count, PrivacyBoundary.maxFilenameLength)
        XCTAssertTrue(sanitizedLong.hasSuffix(".pdf"))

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

    // MARK: - 11. FTS5 Search Performance Benchmark (100 Queries over 1,000+ History & 200 Bookmarks)

    func testFTS5SearchBenchmarkMedianLatencyUnderTenMilliseconds() async throws {
        let db = try BrowserDatabase(databaseURL: makeDatabaseURL(name: "benchmark.sqlite"))

        let engID = BrowserSpace.engineeringID
        let designID = BrowserSpace.designID
        let topics = [
            "swift", "webkit", "sqlite", "performance", "vibrancy",
            "architecture", "concurrency", "sandbox", "typography", "security",
        ]

        // Bulk-seed 1,200 history rows and 220 bookmarks inside a single transaction + FTS rebuild.
        try await db.executeTestWrite { rawDB in
            let baseTime = 1_700_000_000.0
            for i in 0..<1_200 {
                let space = i < 1_000 ? engID : designID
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
            for i in 0..<220 {
                let space = i < 200 ? engID : designID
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
        XCTAssertEqual(counts.history, 1_200)
        XCTAssertEqual(counts.bookmarks, 220)

        let queries = [
            "swift", "webkit", "sqlite", "perf", "vibran",
            "arch", "concur", "sand", "typo", "secur",
        ]

        // Warm up reader pool connection once before timing.
        _ = try await db.searchHistory(spaceID: engID, query: "swift", limit: 10)

        let clock = ContinuousClock()
        var latenciesMs: [Double] = []
        latenciesMs.reserveCapacity(100)

        for index in 0..<100 {
            let query = queries[index % queries.count]
            let elapsed = try await clock.measure {
                let historyResults = try await db.searchHistory(spaceID: engID, query: query, limit: 10)
                let bookmarkResults = try await db.searchBookmarks(spaceID: engID, query: query, limit: 10)
                XCTAssertFalse(historyResults.isEmpty)
                XCTAssertFalse(bookmarkResults.isEmpty)
            }
            let ms = Double(elapsed.components.seconds) * 1_000.0
                + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
            latenciesMs.append(ms)
        }

        let sorted = latenciesMs.sorted()
        let medianMs = sorted[sorted.count / 2]
        let p95Ms = sorted[Int(Double(sorted.count) * 0.95)]

        XCTAssertLessThan(
            medianMs,
            10.0,
            "Expected median FTS5 query latency < 10ms, observed median=\(String(format: "%.2f", medianMs))ms p95=\(String(format: "%.2f", p95Ms))ms"
        )
        try await db.close()
    }
}
