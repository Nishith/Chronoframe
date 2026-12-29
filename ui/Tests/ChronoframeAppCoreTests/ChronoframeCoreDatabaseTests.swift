import Foundation
import SQLite3
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreDatabaseTests: XCTestCase {
    private struct SchemaColumn: Equatable {
        var name: String
        var type: String
        var primaryKeyPosition: Int32
    }

    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeCoreDatabaseTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    func testOrganizerDatabaseMatchesChronoframePragmasAndSchema() throws {
        let databaseURL = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")
        let database = try OrganizerDatabase(url: databaseURL)
        defer { database.close() }

        XCTAssertEqual(try database.journalMode().lowercased(), "wal")
        XCTAssertEqual(try database.synchronousMode(), 2)

        var rawDatabase: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(databaseURL.path, &rawDatabase, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(rawDatabase) }

        XCTAssertEqual(
            try schemaColumns(table: "FileCache", database: rawDatabase),
            [
                SchemaColumn(name: "id", type: "INTEGER", primaryKeyPosition: 1),
                SchemaColumn(name: "path", type: "TEXT", primaryKeyPosition: 2),
                SchemaColumn(name: "hash", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "size", type: "INTEGER", primaryKeyPosition: 0),
                SchemaColumn(name: "mtime", type: "REAL", primaryKeyPosition: 0),
            ]
        )
        XCTAssertEqual(
            try schemaColumns(table: "CopyJobs", database: rawDatabase),
            [
                SchemaColumn(name: "src_path", type: "TEXT", primaryKeyPosition: 1),
                SchemaColumn(name: "dst_path", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "hash", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "status", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "run_id", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "intended_dst_path", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "actual_dst_path", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "mutation_state", type: "TEXT", primaryKeyPosition: 0),
            ]
        )
        XCTAssertEqual(
            try schemaColumns(table: "ReviewOverrides", database: rawDatabase),
            [
                SchemaColumn(name: "identity", type: "TEXT", primaryKeyPosition: 1),
                SchemaColumn(name: "source_path", type: "TEXT", primaryKeyPosition: 2),
                SchemaColumn(name: "capture_date", type: "REAL", primaryKeyPosition: 0),
                SchemaColumn(name: "event_name", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "updated_at", type: "REAL", primaryKeyPosition: 0),
                SchemaColumn(name: "date_conflict_accepted", type: "INTEGER", primaryKeyPosition: 0),
                SchemaColumn(name: "batch_id", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "bucket_tz_offset", type: "INTEGER", primaryKeyPosition: 0),
                SchemaColumn(name: "date_conflict_accepted_source", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "date_is_item_specific", type: "INTEGER", primaryKeyPosition: 0),
            ]
        )
        XCTAssertEqual(
            try schemaColumns(table: "DedupeMutationIdentities", database: rawDatabase),
            [
                SchemaColumn(name: "path", type: "TEXT", primaryKeyPosition: 1),
                SchemaColumn(name: "size", type: "INTEGER", primaryKeyPosition: 0),
                SchemaColumn(name: "mtime", type: "REAL", primaryKeyPosition: 0),
                SchemaColumn(name: "identity", type: "TEXT", primaryKeyPosition: 0),
            ]
        )
    }

    func testSaveAndLoadCacheRecordsRoundTrip() throws {
        let database = try OrganizerDatabase(url: temporaryDirectoryURL.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }

        try database.saveCacheRecords(
            [
                FileCacheRecord(
                    namespace: .destination,
                    path: "/dest/2024/02/14/2024-02-14_001.jpg",
                    identity: FileIdentity(size: 7, digest: "hash-a"),
                    size: 7,
                    modificationTime: 1_700_000_000
                ),
                FileCacheRecord(
                    namespace: .destination,
                    path: "/dest/Duplicate/2024/02/14/2024-02-14_003.jpg",
                    identity: FileIdentity(size: 8, digest: "hash-b"),
                    size: 8,
                    modificationTime: 1_700_000_001
                ),
            ]
        )

        let records = try database.loadCacheRecords(namespace: .destination)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.map(\.path), [
            "/dest/2024/02/14/2024-02-14_001.jpg",
            "/dest/Duplicate/2024/02/14/2024-02-14_003.jpg",
        ])
    }

    func testEnqueueLoadAndUpdateJobsRoundTrip() throws {
        let database = try OrganizerDatabase(url: temporaryDirectoryURL.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }

        try database.enqueueJobs(
            [
                CopyJobRecord(
                    sourcePath: "/src/a.jpg",
                    destinationPath: "/dst/a.jpg",
                    identity: FileIdentity(size: 4, digest: "job-a"),
                    status: .pending
                ),
                CopyJobRecord(
                    sourcePath: "/src/b.jpg",
                    destinationPath: "/dst/b.jpg",
                    identity: FileIdentity(size: 5, digest: "job-b"),
                    status: .pending
                ),
            ]
        )

        XCTAssertEqual(try database.pendingJobCount(), 2)
        XCTAssertEqual(try database.loadCopyJobs(status: .pending).count, 2)

        try database.updateJobStatus(sourcePath: "/src/a.jpg", status: .copied)

        XCTAssertEqual(try database.pendingJobCount(), 1)
        XCTAssertEqual(try database.loadCopyJobs(status: .copied).map(\.sourcePath), ["/src/a.jpg"])
    }

    func testEnqueueReplacesStaleRowsForFreshPlans() throws {
        let database = try OrganizerDatabase(url: temporaryDirectoryURL.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }

        try database.enqueueQueuedJobs([
            QueuedCopyJob(sourcePath: "/src/a.jpg", destinationPath: "/dst/old.jpg", hash: "old", status: .copied),
        ])
        try database.enqueueQueuedJobs([
            QueuedCopyJob(sourcePath: "/src/a.jpg", destinationPath: "/dst/new.jpg", hash: "new", status: .pending),
        ])

        let jobs = try database.loadQueuedJobs()
        XCTAssertEqual(jobs.count, 1)
        XCTAssertEqual(jobs[0].destinationPath, "/dst/new.jpg")
        XCTAssertEqual(jobs[0].hash, "new")
        XCTAssertEqual(jobs[0].status, .pending)
    }

    func testReviewOverridesRoundTripAndDeleteWhenEmpty() throws {
        let database = try OrganizerDatabase(url: temporaryDirectoryURL.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }

        let identity = FileIdentity(size: 12, digest: "review-a")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity,
                sourcePath: "/src/IMG_0001.jpg",
                captureDate: date,
                eventName: "April Trip",
                updatedAt: Date(timeIntervalSince1970: 1_800_000_100)
            )
        )

        let loaded = try XCTUnwrap(database.loadReviewOverride(identity: identity, sourcePath: "/src/IMG_0001.jpg"))
        XCTAssertEqual(loaded.identity, identity)
        XCTAssertEqual(loaded.sourcePath, "/src/IMG_0001.jpg")
        XCTAssertEqual(loaded.captureDate, date)
        XCTAssertEqual(loaded.eventName, "April Trip")
        XCTAssertEqual(try database.loadReviewOverrides().count, 1)

        try database.saveReviewOverride(
            ReviewOverride(identity: identity, sourcePath: "/src/IMG_0001.jpg")
        )

        XCTAssertNil(try database.loadReviewOverride(identity: identity, sourcePath: "/src/IMG_0001.jpg"))
    }

    func testReviewOverrideKeepsAnAcceptedDateConflictOnItsOwn() throws {
        let database = try OrganizerDatabase(url: temporaryDirectoryURL.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }
        let identity = FileIdentity(size: 12, digest: "review-keep")

        // No date and no event: the accepted conflict alone must keep the row.
        try database.saveReviewOverride(
            ReviewOverride(identity: identity, sourcePath: "/src/IMG_0002.jpg", dateConflictAccepted: true)
        )

        let loaded = try XCTUnwrap(database.loadReviewOverride(identity: identity, sourcePath: "/src/IMG_0002.jpg"))
        XCTAssertTrue(loaded.dateConflictAccepted)
        XCTAssertNil(loaded.captureDate)
        XCTAssertNil(loaded.eventName)
        XCTAssertEqual(try database.loadReviewOverrides().map(\.dateConflictAccepted), [true])

        try database.saveReviewOverride(
            ReviewOverride(identity: identity, sourcePath: "/src/IMG_0002.jpg", eventName: "Trip")
        )
        XCTAssertEqual(
            try database.loadReviewOverride(identity: identity, sourcePath: "/src/IMG_0002.jpg")?.dateConflictAccepted,
            false
        )
    }

    func testReviewOverridesSavedBeforeTheAcceptedConflictColumnStillLoad() throws {
        let dbURL = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")
        var rawDatabase: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(dbURL.path, &rawDatabase, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil),
            SQLITE_OK
        )
        let identity = FileIdentity(size: 12, digest: "review-old")
        let legacySQL = """
            CREATE TABLE ReviewOverrides (
                identity TEXT, source_path TEXT, capture_date REAL, event_name TEXT, updated_at REAL,
                PRIMARY KEY (identity, source_path)
            );
            INSERT INTO ReviewOverrides VALUES ('\(identity.rawValue)', '/src/old.jpg', NULL, 'Old Trip', 1.0);
            CREATE TABLE Meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            INSERT INTO Meta VALUES ('schema_version', '3');
        """
        XCTAssertEqual(sqlite3_exec(rawDatabase, legacySQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDatabase)

        let database = try OrganizerDatabase(url: dbURL)
        defer { database.close() }

        XCTAssertEqual(try database.schemaVersion(), OrganizerDatabase.currentSchemaVersion)
        let loaded = try XCTUnwrap(database.loadReviewOverride(identity: identity, sourcePath: "/src/old.jpg"))
        XCTAssertEqual(loaded.eventName, "Old Trip")
        XCTAssertFalse(loaded.dateConflictAccepted)
    }

    func testReviewOverrideRemembersWhichAlternativeTheKeptDateAnswered() throws {
        let database = try OrganizerDatabase(url: temporaryDirectoryURL.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }
        let identity = FileIdentity(size: 12, digest: "review-source")

        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity,
                sourcePath: "/src/IMG_0003.jpg",
                dateConflictAccepted: true,
                dateConflictAcceptedSource: .takeoutMetadata
            )
        )

        let loaded = try XCTUnwrap(database.loadReviewOverride(identity: identity, sourcePath: "/src/IMG_0003.jpg"))
        XCTAssertEqual(loaded.dateConflictAcceptedSource, .takeoutMetadata)
        XCTAssertEqual(try database.loadReviewOverrides().map(\.dateConflictAcceptedSource), [.takeoutMetadata])

        // Saving again without a source (an older kind of decision) clears it.
        try database.saveReviewOverride(
            ReviewOverride(identity: identity, sourcePath: "/src/IMG_0003.jpg", dateConflictAccepted: true)
        )
        XCTAssertNil(try database.loadReviewOverride(identity: identity, sourcePath: "/src/IMG_0003.jpg")?.dateConflictAcceptedSource)
    }

    func testKeptDatesSavedBeforeTheSourceColumnLoadWithoutOne() throws {
        let dbURL = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")
        var rawDatabase: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(dbURL.path, &rawDatabase, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil),
            SQLITE_OK
        )
        let identity = FileIdentity(size: 12, digest: "review-v4")
        let schemaFour = """
            CREATE TABLE ReviewOverrides (
                identity TEXT, source_path TEXT, capture_date REAL, event_name TEXT, updated_at REAL,
                date_conflict_accepted INTEGER,
                PRIMARY KEY (identity, source_path)
            );
            INSERT INTO ReviewOverrides VALUES ('\(identity.rawValue)', '/src/kept.jpg', NULL, NULL, 1.0, 1);
            CREATE TABLE Meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            INSERT INTO Meta VALUES ('schema_version', '4');
        """
        XCTAssertEqual(sqlite3_exec(rawDatabase, schemaFour, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDatabase)

        let database = try OrganizerDatabase(url: dbURL)
        defer { database.close() }

        XCTAssertEqual(try database.schemaVersion(), OrganizerDatabase.currentSchemaVersion)
        let loaded = try XCTUnwrap(database.loadReviewOverride(identity: identity, sourcePath: "/src/kept.jpg"))
        XCTAssertTrue(loaded.dateConflictAccepted)
        XCTAssertNil(loaded.dateConflictAcceptedSource)
    }

    func testRawQueueAndCacheRowsRoundTripWithoutParsingIdentity() throws {
        let database = try OrganizerDatabase(url: temporaryDirectoryURL.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }

        try database.saveRawCacheRecords(
            [
                RawFileCacheRecord(
                    namespace: .destination,
                    path: "/dest/copied.jpg",
                    hash: "raw-hash",
                    size: 11,
                    modificationTime: 1_700_000_010
                ),
            ]
        )
        try database.enqueueQueuedJobs(
            [
                QueuedCopyJob(
                    sourcePath: "/src/raw-a.jpg",
                    destinationPath: "/dst/raw-a.jpg",
                    hash: "raw-job-a",
                    status: .pending
                ),
                QueuedCopyJob(
                    sourcePath: "/src/raw-b.jpg",
                    destinationPath: "/dst/raw-b.jpg",
                    hash: "raw-job-b",
                    status: .copied
                ),
            ]
        )

        XCTAssertEqual(try database.loadRawCacheRecords(namespace: .destination).map(\.hash), ["raw-hash"])
        XCTAssertEqual(try database.loadQueuedJobs().map(\.hash), ["raw-job-a", "raw-job-b"])
    }

    func testLoadQueuedJobsCanPreserveInsertionOrderForResume() throws {
        let database = try OrganizerDatabase(url: temporaryDirectoryURL.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }

        try database.enqueueQueuedJobs(
            [
                QueuedCopyJob(sourcePath: "/src/c.jpg", destinationPath: "/dst/c.jpg", hash: "h3", status: .pending),
                QueuedCopyJob(sourcePath: "/src/a.jpg", destinationPath: "/dst/a.jpg", hash: "h1", status: .pending),
                QueuedCopyJob(sourcePath: "/src/b.jpg", destinationPath: "/dst/b.jpg", hash: "h2", status: .pending),
            ]
        )

        XCTAssertEqual(
            try database.loadQueuedJobs(status: .pending, orderByInsertion: true).map(\.sourcePath),
            ["/src/c.jpg", "/src/a.jpg", "/src/b.jpg"]
        )
        XCTAssertEqual(
            try database.loadQueuedJobs(status: .pending, orderByInsertion: false).map(\.sourcePath),
            ["/src/a.jpg", "/src/b.jpg", "/src/c.jpg"]
        )
    }

    func testEnumerateRawCacheRecordBatchesPreservesPathOrdering() throws {
        let database = try OrganizerDatabase(url: temporaryDirectoryURL.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }

        try database.saveRawCacheRecords(
            [
                RawFileCacheRecord(namespace: .destination, path: "/dest/c.jpg", hash: "c", size: 3, modificationTime: 3),
                RawFileCacheRecord(namespace: .destination, path: "/dest/a.jpg", hash: "a", size: 1, modificationTime: 1),
                RawFileCacheRecord(namespace: .destination, path: "/dest/b.jpg", hash: "b", size: 2, modificationTime: 2),
            ]
        )

        var streamedPaths: [String] = []
        try database.enumerateRawCacheRecordBatches(namespace: .destination, batchSize: 2) { batch in
            streamedPaths.append(contentsOf: batch.map(\.path))
        }

        XCTAssertEqual(streamedPaths, ["/dest/a.jpg", "/dest/b.jpg", "/dest/c.jpg"])
    }

    func testEnumerateQueuedJobBatchesCanPreserveInsertionOrder() throws {
        let database = try OrganizerDatabase(url: temporaryDirectoryURL.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }

        try database.enqueueQueuedJobs(
            [
                QueuedCopyJob(sourcePath: "/src/3.jpg", destinationPath: "/dst/3.jpg", hash: "h3", status: .pending),
                QueuedCopyJob(sourcePath: "/src/1.jpg", destinationPath: "/dst/1.jpg", hash: "h1", status: .pending),
                QueuedCopyJob(sourcePath: "/src/2.jpg", destinationPath: "/dst/2.jpg", hash: "h2", status: .pending),
            ]
        )

        var streamedPaths: [String] = []
        try database.enumerateQueuedJobBatches(status: .pending, orderByInsertion: true, batchSize: 2) { batch in
            streamedPaths.append(contentsOf: batch.map(\.sourcePath))
        }

        XCTAssertEqual(streamedPaths, ["/src/3.jpg", "/src/1.jpg", "/src/2.jpg"])
        XCTAssertEqual(try database.queuedJobCount(status: .pending), 3)
    }

    func testDestinationIndexSnapshotMatchesFastDestSemantics() throws {
        let database = try OrganizerDatabase(url: temporaryDirectoryURL.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }

        try database.saveCacheRecords(
            [
                FileCacheRecord(
                    namespace: .destination,
                    path: "/dest/2024/02/14/2024-02-14_002.jpg",
                    identity: FileIdentity(size: 7, digest: "main"),
                    size: 7,
                    modificationTime: 1_700_000_000
                ),
                FileCacheRecord(
                    namespace: .destination,
                    path: "/dest/Unknown_Date/Unknown_004.mov",
                    identity: FileIdentity(size: 8, digest: "unknown"),
                    size: 8,
                    modificationTime: 1_700_000_001
                ),
                FileCacheRecord(
                    namespace: .destination,
                    path: "/dest/Duplicate/2024/02/14/2024-02-14_005.jpg",
                    identity: FileIdentity(size: 9, digest: "dup"),
                    size: 9,
                    modificationTime: 1_700_000_002
                ),
            ]
        )

        let snapshot = try database.destinationIndexSnapshot()

        XCTAssertEqual(snapshot.pathsByIdentity[FileIdentity(size: 7, digest: "main")], "/dest/2024/02/14/2024-02-14_002.jpg")
        XCTAssertEqual(snapshot.sequenceState.primaryByDate["2024-02-14"], 2)
        XCTAssertEqual(snapshot.sequenceState.primaryByDate["Unknown_Date"], 4)
        XCTAssertEqual(snapshot.sequenceState.duplicatesByDate["2024-02-14"], 5)
    }

    private func schemaColumns(
        table: String,
        database: OpaquePointer?
    ) throws -> [SchemaColumn] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA table_info(\(table));", -1, &statement, nil) == SQLITE_OK else {
            XCTFail("Could not prepare schema query")
            return []
        }
        defer { sqlite3_finalize(statement) }

        var columns: [SchemaColumn] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let name = String(cString: sqlite3_column_text(statement, 1))
            let type = String(cString: sqlite3_column_text(statement, 2))
            let primaryKeyPosition = sqlite3_column_int(statement, 5)
            columns.append(
                SchemaColumn(
                    name: name,
                    type: type,
                    primaryKeyPosition: primaryKeyPosition
                )
            )
        }
        return columns
    }

    // MARK: - Schema versioning & migrations

    func testFreshDatabaseRecordsCurrentSchemaVersion() throws {
        let dbURL = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")
        let database = try OrganizerDatabase(url: dbURL)
        defer { database.close() }

        XCTAssertEqual(try database.schemaVersion(), OrganizerDatabase.currentSchemaVersion)
    }

    func testSchemaVersionIsEightAfterOpen() throws {
        XCTAssertEqual(OrganizerDatabase.currentSchemaVersion, 8)

        let dbURL = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")
        let database = try OrganizerDatabase(url: dbURL)
        defer { database.close() }

        XCTAssertEqual(try database.schemaVersion(), 8)
    }

    func testFreshDatabaseHasBatchColumnsAndTables() throws {
        let dbURL = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")
        let database = try OrganizerDatabase(url: dbURL)
        defer { database.close() }

        var rawDatabase: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &rawDatabase, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(rawDatabase) }

        let overrideColumns = try schemaColumns(table: "ReviewOverrides", database: rawDatabase)
        XCTAssertEqual(
            overrideColumns.suffix(4),
            [
                SchemaColumn(name: "batch_id", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "bucket_tz_offset", type: "INTEGER", primaryKeyPosition: 0),
                SchemaColumn(name: "date_conflict_accepted_source", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "date_is_item_specific", type: "INTEGER", primaryKeyPosition: 0),
            ]
        )
        XCTAssertEqual(
            try schemaColumns(table: "ReviewOverrideBatches", database: rawDatabase),
            [
                SchemaColumn(name: "batch_id", type: "TEXT", primaryKeyPosition: 1),
                SchemaColumn(name: "created_at", type: "REAL", primaryKeyPosition: 0),
                SchemaColumn(name: "kind", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "detail", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "item_count", type: "INTEGER", primaryKeyPosition: 0),
                SchemaColumn(name: "undone_at", type: "REAL", primaryKeyPosition: 0),
            ]
        )
        XCTAssertEqual(
            try schemaColumns(table: "ReviewOverrideBatchItems", database: rawDatabase),
            [
                SchemaColumn(name: "batch_id", type: "TEXT", primaryKeyPosition: 1),
                SchemaColumn(name: "identity", type: "TEXT", primaryKeyPosition: 2),
                SchemaColumn(name: "source_path", type: "TEXT", primaryKeyPosition: 3),
                SchemaColumn(name: "written_capture_date", type: "REAL", primaryKeyPosition: 0),
                SchemaColumn(name: "written_bucket_tz_offset", type: "INTEGER", primaryKeyPosition: 0),
                SchemaColumn(name: "prior_capture_date", type: "REAL", primaryKeyPosition: 0),
                SchemaColumn(name: "prior_bucket_tz_offset", type: "INTEGER", primaryKeyPosition: 0),
                SchemaColumn(name: "prior_conflict_accepted", type: "INTEGER", primaryKeyPosition: 0),
                SchemaColumn(name: "prior_batch_id", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "prior_inherited", type: "INTEGER", primaryKeyPosition: 0),
                SchemaColumn(name: "prior_event_name", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "prior_conflict_accepted_source", type: "TEXT", primaryKeyPosition: 0),
                SchemaColumn(name: "prior_date_is_item_specific", type: "INTEGER", primaryKeyPosition: 0),
            ]
        )
    }

    private func writeVersion4File(at url: URL, overridesTableSQL: String) throws {
        var rawDatabase: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(url.path, &rawDatabase, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil),
            SQLITE_OK
        )
        defer { sqlite3_close(rawDatabase) }
        let sql = """
            \(overridesTableSQL)
            INSERT INTO ReviewOverrides (identity, source_path, capture_date, event_name, updated_at, date_conflict_accepted)
                VALUES ('11_dated', '/src/dated.jpg', 1700000000.0, NULL, 5.0, 0);
            INSERT INTO ReviewOverrides (identity, source_path, capture_date, event_name, updated_at, date_conflict_accepted)
                VALUES ('12_event', '/src/event.jpg', NULL, 'Beach', 6.0, 0);
            INSERT INTO ReviewOverrides (identity, source_path, capture_date, event_name, updated_at, date_conflict_accepted)
                VALUES ('13_kept', '/src/kept.jpg', NULL, NULL, 7.0, 1);
            CREATE TABLE Meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            INSERT INTO Meta VALUES ('schema_version', '4');
        """
        XCTAssertEqual(sqlite3_exec(rawDatabase, sql, nil, nil, nil), SQLITE_OK)
    }

    private let versionFourOverridesTable = """
        CREATE TABLE ReviewOverrides (
            identity TEXT, source_path TEXT, capture_date REAL, event_name TEXT, updated_at REAL,
            date_conflict_accepted INTEGER,
            PRIMARY KEY (identity, source_path)
        );
        """

    private func assertVersionFourOverridesSurvived(_ database: OrganizerDatabase) throws {
        let overrides = try database.loadReviewOverrides()
        XCTAssertEqual(overrides.count, 3)
        let byPath = Dictionary(uniqueKeysWithValues: overrides.map { ($0.sourcePath, $0) })
        XCTAssertEqual(byPath["/src/dated.jpg"]?.captureDate, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(byPath["/src/event.jpg"]?.eventName, "Beach")
        XCTAssertEqual(byPath["/src/kept.jpg"]?.dateConflictAccepted, true)
        for override in overrides {
            XCTAssertNil(override.batchID)
            XCTAssertNil(override.bucketTimeZoneOffsetSeconds)
        }
    }

    func testVersion4DatabaseMigratesToVersion8KeepingEveryOverride() throws {
        let dbURL = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")
        try writeVersion4File(at: dbURL, overridesTableSQL: versionFourOverridesTable)

        let database = try OrganizerDatabase(url: dbURL)
        defer { database.close() }

        XCTAssertEqual(try database.schemaVersion(), 8)
        try assertVersionFourOverridesSurvived(database)

        var rawDatabase: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &rawDatabase, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(rawDatabase) }
        XCTAssertEqual(
            try schemaColumns(table: "ReviewOverrides", database: rawDatabase).map(\.name),
            [
                "identity", "source_path", "capture_date", "event_name", "updated_at",
                "date_conflict_accepted", "batch_id", "bucket_tz_offset", "date_conflict_accepted_source",
                "date_is_item_specific",
            ]
        )
        XCTAssertEqual(try schemaColumns(table: "ReviewOverrideBatches", database: rawDatabase).count, 6)
        XCTAssertEqual(try schemaColumns(table: "ReviewOverrideBatchItems", database: rawDatabase).count, 13)

        // The migrated file takes a batch end to end.
        let identity = try XCTUnwrap(FileIdentity(rawValue: "11_dated"))
        let batchID = UUID()
        _ = try database.applyReviewOverrideBatch(
            id: batchID,
            kind: "shift",
            detail: "{}",
            createdAt: Date(timeIntervalSince1970: 10),
            entries: [
                ReviewOverrideBatchEntry(
                    identity: identity,
                    sourcePath: "/src/dated.jpg",
                    captureDate: Date(timeIntervalSince1970: 1_700_003_600),
                    bucketTimeZoneOffsetSeconds: nil
                ),
            ]
        )
        _ = try database.undoReviewOverrideBatch(id: batchID, undoneAt: Date(timeIntervalSince1970: 20))
        try assertVersionFourOverridesSurvived(database)
    }

    func testVersion5DatabaseFromBatchClockMigratesToVersion8KeepingBatchColumns() throws {
        // A v5 file as the batch camera-clock change wrote it: batch columns, no
        // Takeout kept-source column.
        let dbURL = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")
        let batchID = UUID()
        var rawDatabase: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(dbURL.path, &rawDatabase, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil),
            SQLITE_OK
        )
        let schemaFive = """
            CREATE TABLE ReviewOverrides (
                identity TEXT, source_path TEXT, capture_date REAL, event_name TEXT, updated_at REAL,
                date_conflict_accepted INTEGER, batch_id TEXT, bucket_tz_offset INTEGER,
                PRIMARY KEY (identity, source_path)
            );
            INSERT INTO ReviewOverrides VALUES ('11_shifted', '/src/shifted.jpg', 1700000000.0, NULL, 5.0, 0, '\(batchID.uuidString)', 3600);
            INSERT INTO ReviewOverrides VALUES ('12_kept', '/src/kept.jpg', NULL, NULL, 6.0, 1, NULL, NULL);
            CREATE TABLE Meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            INSERT INTO Meta VALUES ('schema_version', '5');
        """
        XCTAssertEqual(sqlite3_exec(rawDatabase, schemaFive, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDatabase)

        let database = try OrganizerDatabase(url: dbURL)
        defer { database.close() }

        XCTAssertEqual(try database.schemaVersion(), 8)
        let byPath = Dictionary(uniqueKeysWithValues: try database.loadReviewOverrides().map { ($0.sourcePath, $0) })
        XCTAssertEqual(byPath.count, 2)
        XCTAssertEqual(byPath["/src/shifted.jpg"]?.batchID, batchID)
        XCTAssertEqual(byPath["/src/shifted.jpg"]?.bucketTimeZoneOffsetSeconds, 3600)
        XCTAssertEqual(byPath["/src/shifted.jpg"]?.captureDate, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertNil(byPath["/src/shifted.jpg"]?.dateConflictAcceptedSource)
        XCTAssertEqual(byPath["/src/kept.jpg"]?.dateConflictAccepted, true)
        XCTAssertNil(byPath["/src/kept.jpg"]?.dateConflictAcceptedSource)

        // The new column and the batch columns round-trip together.
        let identity = try XCTUnwrap(FileIdentity(rawValue: "13_both"))
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity,
                sourcePath: "/src/both.jpg",
                dateConflictAccepted: true,
                dateConflictAcceptedSource: .takeoutMetadata,
                bucketTimeZoneOffsetSeconds: -18000,
                batchID: batchID
            )
        )
        let both = try XCTUnwrap(database.loadReviewOverride(identity: identity, sourcePath: "/src/both.jpg"))
        XCTAssertEqual(both.dateConflictAcceptedSource, .takeoutMetadata)
        XCTAssertEqual(both.bucketTimeZoneOffsetSeconds, -18000)
        XCTAssertEqual(both.batchID, batchID)
        let listed = try XCTUnwrap(database.loadReviewOverrides().first { $0.sourcePath == "/src/both.jpg" })
        XCTAssertEqual(listed.dateConflictAcceptedSource, .takeoutMetadata)
        XCTAssertEqual(listed.batchID, batchID)
    }

    // AGENTS-INVARIANT: 36
    func testVersion6DatabaseMigratesToVersion8PreservingExistingBatchItemsAndConflictSources() throws {
        try checkBatchUpgrade(fromVersion: 6)
    }

    // AGENTS-INVARIANT: 38
    func testVersion7DatabaseMigratesToVersion8PreservingScopeAndBatchUndo() throws {
        try checkBatchUpgrade(fromVersion: 7)
    }

    private func checkBatchUpgrade(fromVersion version: Int) throws {
        let dbURL = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")
        let legacyBatchID = UUID()
        var rawDatabase: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(dbURL.path, &rawDatabase, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil),
            SQLITE_OK
        )
        let schemaSix = """
            CREATE TABLE ReviewOverrides (
                identity TEXT, source_path TEXT, capture_date REAL, event_name TEXT, updated_at REAL,
                date_conflict_accepted INTEGER, batch_id TEXT, bucket_tz_offset INTEGER, date_conflict_accepted_source TEXT,
                PRIMARY KEY (identity, source_path)
            );
            CREATE TABLE ReviewOverrideBatches (
                batch_id TEXT PRIMARY KEY, created_at REAL NOT NULL, kind TEXT NOT NULL,
                detail TEXT NOT NULL, item_count INTEGER NOT NULL, undone_at REAL
            );
            CREATE TABLE ReviewOverrideBatchItems (
                batch_id TEXT NOT NULL, identity TEXT NOT NULL, source_path TEXT NOT NULL,
                written_capture_date REAL NOT NULL, written_bucket_tz_offset INTEGER,
                prior_capture_date REAL, prior_bucket_tz_offset INTEGER,
                prior_conflict_accepted INTEGER NOT NULL DEFAULT 0, prior_batch_id TEXT,
                prior_inherited INTEGER NOT NULL DEFAULT 0, prior_event_name TEXT,
                PRIMARY KEY (batch_id, identity, source_path)
            );
            INSERT INTO ReviewOverrides VALUES ('11_legacy', '/src/legacy.jpg', 1700003600.0, NULL, 10.0, 0, '\(legacyBatchID.uuidString)', NULL, NULL);
            INSERT INTO ReviewOverrideBatches VALUES ('\(legacyBatchID.uuidString)', 10.0, 'shift', '{}', 1, NULL);
            INSERT INTO ReviewOverrideBatchItems VALUES ('\(legacyBatchID.uuidString)', '11_legacy', '/src/legacy.jpg', 1700003600.0, NULL, NULL, NULL, 1, NULL, 0, NULL);
            CREATE TABLE Meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            INSERT INTO Meta VALUES ('schema_version', '6');
        """
        XCTAssertEqual(sqlite3_exec(rawDatabase, schemaSix, nil, nil, nil), SQLITE_OK)
        if version == 7 {
            let upgrade = """
                ALTER TABLE ReviewOverrideBatchItems ADD COLUMN prior_conflict_accepted_source TEXT;
                UPDATE ReviewOverrideBatchItems SET prior_conflict_accepted_source = '\(DateResolutionSource.takeoutMetadata.rawValue)';
                UPDATE Meta SET value = '7' WHERE key = 'schema_version';
            """
            XCTAssertEqual(sqlite3_exec(rawDatabase, upgrade, nil, nil, nil), SQLITE_OK)
        }
        sqlite3_close(rawDatabase)

        let database = try OrganizerDatabase(url: dbURL)
        defer { database.close() }

        XCTAssertEqual(try database.schemaVersion(), 8)

        // The prior conflict source first appeared in v7. Neither schema had a scope flag.
        let legacyUndo = try database.undoReviewOverrideBatch(id: legacyBatchID, undoneAt: Date(timeIntervalSince1970: 20))
        XCTAssertEqual(legacyUndo, ReviewOverrideBatchUndoResult(restored: 1, removed: 0, keptBecauseChanged: 0))
        let legacyIdentity = try XCTUnwrap(FileIdentity(rawValue: "11_legacy"))
        let restoredLegacy = try XCTUnwrap(database.loadReviewOverride(identity: legacyIdentity, sourcePath: "/src/legacy.jpg"))
        XCTAssertTrue(restoredLegacy.dateConflictAccepted)
        XCTAssertEqual(restoredLegacy.dateConflictAcceptedSource, version == 7 ? .takeoutMetadata : nil)
        XCTAssertFalse(restoredLegacy.dateIsItemSpecific)

        // Newly applied batch on the migrated database preserves dateConflictAcceptedSource across undo.
        let takeoutIdentity = try XCTUnwrap(FileIdentity(rawValue: "12_takeout"))
        try database.saveReviewOverride(
            ReviewOverride(
                identity: takeoutIdentity,
                sourcePath: "/src/takeout.jpg",
                dateConflictAccepted: true,
                dateConflictAcceptedSource: .takeoutMetadata
            )
        )
        let newBatchID = UUID()
        _ = try database.applyReviewOverrideBatch(
            id: newBatchID,
            kind: "shift",
            detail: "{}",
            createdAt: Date(timeIntervalSince1970: 30),
            entries: [
                ReviewOverrideBatchEntry(
                    identity: takeoutIdentity,
                    sourcePath: "/src/takeout.jpg",
                    captureDate: Date(timeIntervalSince1970: 1_700_007_200),
                    bucketTimeZoneOffsetSeconds: nil
                ),
            ]
        )
        _ = try database.undoReviewOverrideBatch(id: newBatchID, undoneAt: Date(timeIntervalSince1970: 40))
        let restoredTakeout = try XCTUnwrap(database.loadReviewOverride(identity: takeoutIdentity, sourcePath: "/src/takeout.jpg"))
        XCTAssertTrue(restoredTakeout.dateConflictAccepted)
        XCTAssertEqual(restoredTakeout.dateConflictAcceptedSource, .takeoutMetadata)
    }

    func testVersion6MigrationToleratesPreExistingPriorConflictAcceptedSourceColumn() throws {
        let dbURL = temporaryDirectoryURL.appendingPathComponent("v6-already-has-col.db")
        var rawDatabase: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(dbURL.path, &rawDatabase, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil),
            SQLITE_OK
        )
        let sql = """
            CREATE TABLE ReviewOverrideBatchItems (
                batch_id TEXT NOT NULL, identity TEXT NOT NULL, source_path TEXT NOT NULL,
                written_capture_date REAL NOT NULL, written_bucket_tz_offset INTEGER,
                prior_capture_date REAL, prior_bucket_tz_offset INTEGER,
                prior_conflict_accepted INTEGER NOT NULL DEFAULT 0, prior_batch_id TEXT,
                prior_inherited INTEGER NOT NULL DEFAULT 0, prior_event_name TEXT,
                prior_conflict_accepted_source TEXT,
                PRIMARY KEY (batch_id, identity, source_path)
            );
            CREATE TABLE Meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            INSERT INTO Meta VALUES ('schema_version', '6');
        """
        XCTAssertEqual(sqlite3_exec(rawDatabase, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDatabase)

        let database = try OrganizerDatabase(url: dbURL)
        defer { database.close() }
        XCTAssertEqual(try database.schemaVersion(), 8)
    }

    func testMigrationToleratesColumnsThatAlreadyExist() throws {
        // A v4 file whose ReviewOverrides table already carries one of the new
        // columns (a half-applied earlier attempt) still migrates cleanly.
        let oneColumnURL = temporaryDirectoryURL.appendingPathComponent("one-column.db")
        try writeVersion4File(
            at: oneColumnURL,
            overridesTableSQL: """
                CREATE TABLE ReviewOverrides (
                    identity TEXT, source_path TEXT, capture_date REAL, event_name TEXT, updated_at REAL,
                    date_conflict_accepted INTEGER, batch_id TEXT,
                    PRIMARY KEY (identity, source_path)
                );
                """
        )
        let oneColumn = try OrganizerDatabase(url: oneColumnURL)
        XCTAssertEqual(try oneColumn.schemaVersion(), 8)
        try assertVersionFourOverridesSurvived(oneColumn)
        oneColumn.close()

        let bothColumnsURL = temporaryDirectoryURL.appendingPathComponent("both-columns.db")
        try writeVersion4File(
            at: bothColumnsURL,
            overridesTableSQL: """
                CREATE TABLE ReviewOverrides (
                    identity TEXT, source_path TEXT, capture_date REAL, event_name TEXT, updated_at REAL,
                    date_conflict_accepted INTEGER, batch_id TEXT, bucket_tz_offset INTEGER,
                    PRIMARY KEY (identity, source_path)
                );
                """
        )
        let bothColumns = try OrganizerDatabase(url: bothColumnsURL)
        defer { bothColumns.close() }
        XCTAssertEqual(try bothColumns.schemaVersion(), 8)
        try assertVersionFourOverridesSurvived(bothColumns)

        var rawDatabase: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(bothColumnsURL.path, &rawDatabase, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(rawDatabase) }
        XCTAssertEqual(try schemaColumns(table: "ReviewOverrides", database: rawDatabase).count, 10)
    }

    func testRunPendingMigrationsIsIdempotentOnExistingDatabase() throws {
        let dbURL = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")
        // First open: initial migration runs.
        let firstOpen = try OrganizerDatabase(url: dbURL)
        XCTAssertEqual(try firstOpen.schemaVersion(), OrganizerDatabase.currentSchemaVersion)
        firstOpen.close()

        // Second open: migrations are already applied — runPendingMigrations
        // detects the recorded version equals the target and returns without
        // touching the database.
        let reopened = try OrganizerDatabase(url: dbURL)
        defer { reopened.close() }
        try reopened.runPendingMigrations()
        XCTAssertEqual(try reopened.schemaVersion(), OrganizerDatabase.currentSchemaVersion)
    }

    func testLegacyDatabaseWithoutMetaTableIsMigratedToCurrentVersion() throws {
        // Simulate a database that pre-dates the Meta table by creating one
        // via raw SQL that only carries the legacy tables. After opening
        // through OrganizerDatabase, the Meta table must exist and report
        // the current schema version — without dropping or rewriting any of
        // the legacy table data.
        let dbURL = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")

        var rawDatabase: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(dbURL.path, &rawDatabase, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil),
            SQLITE_OK
        )
        // `.source` namespace is rawValue == 1 (see CacheNamespace).
        let legacySQL = """
            CREATE TABLE FileCache (
                id INTEGER, path TEXT, hash TEXT, size INTEGER, mtime REAL,
                PRIMARY KEY (id, path)
            );
            INSERT INTO FileCache VALUES (1, '/legacy/a.jpg', '5_legacyhash', 5, 1.0);
        """
        XCTAssertEqual(sqlite3_exec(rawDatabase, legacySQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDatabase)

        let database = try OrganizerDatabase(url: dbURL)
        defer { database.close() }

        XCTAssertEqual(try database.schemaVersion(), OrganizerDatabase.currentSchemaVersion)
        // Legacy row must still be present — migration is non-destructive.
        XCTAssertEqual(try database.cacheRecordCount(namespace: .source), 1)
    }

    // MARK: - WAL checkpoint

    func testCheckpointSucceedsOnIdleDatabase() throws {
        let dbURL = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")
        let database = try OrganizerDatabase(url: dbURL)
        defer { database.close() }

        // Idle checkpoint must succeed and leave the WAL bounded. There is
        // no concurrent reader, so checkpoint can truncate fully.
        XCTAssertNoThrow(try database.checkpoint())
    }

    func testCheckpointThrowsWhenDatabaseClosed() throws {
        let dbURL = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")
        let database = try OrganizerDatabase(url: dbURL)
        database.close()

        XCTAssertThrowsError(try database.checkpoint()) { error in
            guard case OrganizerDatabaseError.databaseClosed = error else {
                XCTFail("Expected databaseClosed, got \(error)")
                return
            }
        }
    }
}
