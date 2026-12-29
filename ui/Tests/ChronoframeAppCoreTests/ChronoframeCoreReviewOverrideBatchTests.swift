import Foundation
import SQLite3
import XCTest
@testable import ChronoframeCore

/// Schema v5 batch ledger (BCL WP-01 / C-01). Everything here is synchronous
/// and uses one connection at a time; nothing creates an UndoManager.
final class ChronoframeCoreReviewOverrideBatchTests: XCTestCase {
    private struct InjectedFailure: Error {}

    private var temporaryDirectoryURL: URL!
    private var databaseURL: URL!
    private var database: OrganizerDatabase!

    private let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeCoreReviewOverrideBatchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
        databaseURL = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")
        database = try OrganizerDatabase(url: databaseURL)
    }

    override func tearDownWithError() throws {
        database?.close()
        database = nil
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        databaseURL = nil
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func identity(_ number: Int) -> FileIdentity {
        FileIdentity(size: Int64(100 + number), digest: "digest-\(number)")
    }

    private func path(_ number: Int) -> String {
        "/source/IMG_\(number).jpg"
    }

    private func entry(
        _ number: Int,
        date: Date? = nil,
        offset: Int? = nil
    ) -> ReviewOverrideBatchEntry {
        ReviewOverrideBatchEntry(
            identity: identity(number),
            sourcePath: path(number),
            captureDate: date ?? baseDate.addingTimeInterval(TimeInterval(number) * 60),
            bucketTimeZoneOffsetSeconds: offset
        )
    }

    private func load(_ number: Int) throws -> ReviewOverride? {
        try database.loadReviewOverride(identity: identity(number), sourcePath: path(number))
    }

    @discardableResult
    private func apply(
        _ id: UUID = UUID(),
        entries: [ReviewOverrideBatchEntry],
        createdAt: Date? = nil
    ) throws -> ReviewOverrideBatchRecord {
        try database.applyReviewOverrideBatch(
            id: id,
            kind: "shift",
            detail: #"{"seconds":3600}"#,
            createdAt: createdAt ?? baseDate,
            entries: entries
        )
    }

    /// Reads every row of the three override tables through a separate
    /// read-only connection, as text, in insertion order.
    private func dumpTables() throws -> [String: [[String]]] {
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(databaseURL.path, &raw, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(raw) }

        var result: [String: [[String]]] = [:]
        for table in ["ReviewOverrides", "ReviewOverrideBatches", "ReviewOverrideBatchItems"] {
            var statement: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(raw, "SELECT * FROM \(table) ORDER BY rowid", -1, &statement, nil), SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            var rows: [[String]] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                var row: [String] = []
                for column in 0..<sqlite3_column_count(statement) {
                    if sqlite3_column_type(statement, column) == SQLITE_NULL {
                        row.append("NULL")
                    } else {
                        row.append(sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "")
                    }
                }
                rows.append(row)
            }
            result[table] = rows
        }
        return result
    }

    private struct ItemRow: Equatable {
        var writtenDate: Double
        var writtenOffset: Int64?
        var priorDate: Double?
        var priorOffset: Int64?
        var priorConflictAccepted: Int32
        var priorBatchID: String?
    }

    private func itemRow(batch: UUID, number: Int) throws -> ItemRow? {
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(databaseURL.path, &raw, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(raw) }
        var statement: OpaquePointer?
        let sql = """
            SELECT written_capture_date, written_bucket_tz_offset, prior_capture_date, prior_bucket_tz_offset,
                   prior_conflict_accepted, prior_batch_id
            FROM ReviewOverrideBatchItems WHERE batch_id = ? AND identity = ? AND source_path = ?
            """
        XCTAssertEqual(sqlite3_prepare_v2(raw, sql, -1, &statement, nil), SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, batch.uuidString, -1, OrganizerDatabase.sqliteTransient)
        sqlite3_bind_text(statement, 2, identity(number).rawValue, -1, OrganizerDatabase.sqliteTransient)
        sqlite3_bind_text(statement, 3, path(number), -1, OrganizerDatabase.sqliteTransient)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        func optionalInt(_ column: Int32) -> Int64? {
            sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, column)
        }
        return ItemRow(
            writtenDate: sqlite3_column_double(statement, 0),
            writtenOffset: optionalInt(1),
            priorDate: sqlite3_column_type(statement, 2) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 2),
            priorOffset: optionalInt(3),
            priorConflictAccepted: sqlite3_column_int(statement, 4),
            priorBatchID: sqlite3_column_text(statement, 5).map { String(cString: $0) }
        )
    }

    private func scalar(_ sql: String) throws -> Int {
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(databaseURL.path, &raw, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(raw) }
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(raw, sql, -1, &statement, nil), SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        return Int(sqlite3_column_int64(statement, 0))
    }

    // MARK: - Apply

    func testApplyWritesRowsWithBatchIDAndRecordsPriorState() throws {
        let id = UUID()
        let createdAt = baseDate.addingTimeInterval(500)
        let record = try database.applyReviewOverrideBatch(
            id: id,
            kind: "shift",
            detail: #"{"seconds":-7200}"#,
            createdAt: createdAt,
            entries: [entry(1, offset: 18_000), entry(2)]
        )

        XCTAssertEqual(record.id, id)
        XCTAssertEqual(record.kind, "shift")
        XCTAssertEqual(record.detail, #"{"seconds":-7200}"#)
        XCTAssertEqual(record.itemCount, 2)
        XCTAssertEqual(record.createdAt, createdAt)
        XCTAssertNil(record.undoneAt)

        let first = try XCTUnwrap(load(1))
        XCTAssertEqual(first.batchID, id)
        XCTAssertEqual(first.captureDate, entry(1).captureDate)
        XCTAssertEqual(first.bucketTimeZoneOffsetSeconds, 18_000)
        XCTAssertNil(first.eventName)
        XCTAssertFalse(first.dateConflictAccepted)
        XCTAssertEqual(first.updatedAt, createdAt)

        let second = try XCTUnwrap(load(2))
        XCTAssertEqual(second.batchID, id)
        XCTAssertNil(second.bucketTimeZoneOffsetSeconds)

        // No row existed before, so every prior value is empty.
        XCTAssertEqual(
            try itemRow(batch: id, number: 1),
            ItemRow(
                writtenDate: entry(1).captureDate.timeIntervalSince1970,
                writtenOffset: 18_000,
                priorDate: nil,
                priorOffset: nil,
                priorConflictAccepted: 0,
                priorBatchID: nil
            )
        )
        XCTAssertEqual(try itemRow(batch: id, number: 2)?.writtenOffset, nil)
        XCTAssertEqual(try scalar("SELECT item_count FROM ReviewOverrideBatches"), 2)
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM ReviewOverrideBatchItems"), 2)
    }

    func testApplyKeepsAnExistingEventNameAndClearsTheKeptDecision() throws {
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity(1),
                sourcePath: path(1),
                eventName: "Beach Week",
                dateConflictAccepted: true
            )
        )

        let id = UUID()
        try apply(id, entries: [entry(1)])

        let row = try XCTUnwrap(load(1))
        XCTAssertEqual(row.eventName, "Beach Week")
        XCTAssertFalse(row.dateConflictAccepted)
        XCTAssertEqual(row.captureDate, entry(1).captureDate)
        XCTAssertEqual(row.batchID, id)
        XCTAssertEqual(try itemRow(batch: id, number: 1)?.priorConflictAccepted, 1)
    }

    // AGENTS-INVARIANT: 36
    func testApplyIsAllOrNothingWhenAnEntryFails() throws {
        try database.saveReviewOverride(
            ReviewOverride(identity: identity(1), sourcePath: path(1), captureDate: baseDate, eventName: "Kept")
        )
        try database.saveReviewOverride(
            ReviewOverride(identity: identity(9), sourcePath: path(9), dateConflictAccepted: true)
        )
        // One earlier batch so the ledger tables are non-empty before the failure.
        try apply(UUID(), entries: [entry(7)], createdAt: baseDate.addingTimeInterval(-10))
        let before = try dumpTables()
        let batchesBefore = try database.loadReviewOverrideBatches()

        var writtenWhenFailed = 0
        XCTAssertThrowsError(
            try database.applyReviewOverrideBatch(
                id: UUID(),
                kind: "shift",
                detail: "{}",
                createdAt: baseDate,
                entries: (1...5).map { entry($0) },
                afterEntry: { written in
                    writtenWhenFailed = written
                    if written == 3 { throw InjectedFailure() }
                }
            )
        ) { error in
            XCTAssertTrue(error is InjectedFailure, "The injected error is rethrown unchanged, got \(error)")
        }

        XCTAssertEqual(writtenWhenFailed, 3)
        XCTAssertEqual(try dumpTables(), before)
        XCTAssertEqual(try database.loadReviewOverrideBatches(), batchesBefore)
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM ReviewOverrideBatches"), 1)

        // The connection is usable afterwards (the transaction was rolled back).
        XCTAssertNoThrow(try apply(UUID(), entries: [entry(4)]))
    }

    func testApplyReplacingAHandMadeRowRemembersItsPriorDate() throws {
        let handDate = baseDate.addingTimeInterval(-86_400)
        try database.saveReviewOverride(
            ReviewOverride(identity: identity(1), sourcePath: path(1), captureDate: handDate)
        )

        let id = UUID()
        try apply(id, entries: [entry(1, offset: 3_600)])

        let item = try XCTUnwrap(itemRow(batch: id, number: 1))
        XCTAssertEqual(item.priorDate, handDate.timeIntervalSince1970)
        XCTAssertNil(item.priorOffset)
        XCTAssertNil(item.priorBatchID)
        XCTAssertEqual(try load(1)?.captureDate, entry(1).captureDate)
        XCTAssertEqual(try load(1)?.bucketTimeZoneOffsetSeconds, 3_600)
    }

    // MARK: - Undo

    // AGENTS-INVARIANT: 36
    func testUndoDeletesRowsTheBatchCreated() throws {
        let id = UUID()
        try apply(id, entries: [entry(1), entry(2, offset: 7_200)])

        let result = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate.addingTimeInterval(60))

        XCTAssertEqual(result, ReviewOverrideBatchUndoResult(restored: 0, removed: 2, keptBecauseChanged: 0))
        XCTAssertNil(try load(1))
        XCTAssertNil(try load(2))
        XCTAssertEqual(try database.loadReviewOverrides(), [])
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM ReviewOverrides"), 0)
    }

    // AGENTS-INVARIANT: 36
    func testUndoRestoresTheDateOfRowsTheBatchReplaced() throws {
        let handDate = baseDate.addingTimeInterval(-86_400)
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity(1),
                sourcePath: path(1),
                captureDate: handDate,
                bucketTimeZoneOffsetSeconds: 3_600
            )
        )
        try database.saveReviewOverride(
            ReviewOverride(identity: identity(2), sourcePath: path(2), dateConflictAccepted: true)
        )

        let id = UUID()
        try apply(id, entries: [entry(1, offset: 18_000), entry(2)])
        let result = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate.addingTimeInterval(60))

        XCTAssertEqual(result, ReviewOverrideBatchUndoResult(restored: 2, removed: 0, keptBecauseChanged: 0))
        let first = try XCTUnwrap(load(1))
        XCTAssertEqual(first.captureDate, handDate)
        XCTAssertEqual(first.bucketTimeZoneOffsetSeconds, 3_600)
        XCTAssertNil(first.batchID)
        // The kept decision the batch cleared comes back.
        let second = try XCTUnwrap(load(2))
        XCTAssertNil(second.captureDate)
        XCTAssertTrue(second.dateConflictAccepted)
        XCTAssertNil(second.batchID)
    }

    // AGENTS-INVARIANT: 36
    func testUndoKeepsRowsWhoseDateWasChangedSinceTheBatch() throws {
        let id = UUID()
        try apply(id, entries: [entry(1)])
        let editedDate = baseDate.addingTimeInterval(5 * 86_400)
        try database.saveReviewOverride(
            ReviewOverride(identity: identity(1), sourcePath: path(1), captureDate: editedDate)
        )
        let before = try XCTUnwrap(load(1))

        let result = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate.addingTimeInterval(60))

        XCTAssertEqual(result, ReviewOverrideBatchUndoResult(restored: 0, removed: 0, keptBecauseChanged: 1))
        XCTAssertEqual(try load(1), before)
        XCTAssertEqual(before.captureDate, editedDate)
    }

    // AGENTS-INVARIANT: 36
    func testUndoKeepsAnEventNameAddedAfterTheBatchAndDropsOnlyTheDate() throws {
        let id = UUID()
        try apply(id, entries: [entry(1, offset: 18_000)])
        // A hand edit through the existing path: same date and offset, an event
        // name added, no batch id.
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity(1),
                sourcePath: path(1),
                captureDate: entry(1).captureDate,
                eventName: "Wedding",
                bucketTimeZoneOffsetSeconds: 18_000
            )
        )

        let result = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate.addingTimeInterval(60))

        XCTAssertEqual(result, ReviewOverrideBatchUndoResult(restored: 1, removed: 0, keptBecauseChanged: 0))
        let row = try XCTUnwrap(load(1))
        XCTAssertEqual(row.eventName, "Wedding")
        XCTAssertNil(row.captureDate)
        XCTAssertNil(row.bucketTimeZoneOffsetSeconds)
        XCTAssertNil(row.batchID)
        XCTAssertFalse(row.dateConflictAccepted)
    }

    // MARK: - Exact twins and the identity fallback

    /// Another copy of `identity(1)` at its own path.
    private func twin(_ suffix: String, minutes: Int = 1) -> ReviewOverrideBatchEntry {
        ReviewOverrideBatchEntry(
            identity: identity(1),
            sourcePath: "/source/twin_\(suffix).jpg",
            captureDate: baseDate.addingTimeInterval(TimeInterval(minutes) * 60),
            bucketTimeZoneOffsetSeconds: nil
        )
    }

    private func loadTwin(_ suffix: String) throws -> ReviewOverride? {
        try database.loadReviewOverride(identity: identity(1), sourcePath: "/source/twin_\(suffix).jpg")
    }

    private func saveTwinEventName(_ name: String, suffix: String) throws {
        try database.saveReviewOverride(
            ReviewOverride(identity: identity(1), sourcePath: "/source/twin_\(suffix).jpg", eventName: name)
        )
    }

    // AGENTS-INVARIANT: 36
    func testApplyCarriesTheIdentityFallbackEventNameToATwinsOwnRow() throws {
        // The planner gives an identical file the lone override's event name, so the twin's own row keeps it.
        try saveTwinEventName("Wedding", suffix: "a")
        let id = UUID()

        try apply(id, entries: [twin("b")])

        let row = try XCTUnwrap(loadTwin("b"))
        XCTAssertEqual(row.eventName, "Wedding")
        XCTAssertEqual(row.captureDate, twin("b").captureDate)
        XCTAssertEqual(row.batchID, id)
        // The lone row itself is untouched.
        let lone = try XCTUnwrap(loadTwin("a"))
        XCTAssertEqual(lone.eventName, "Wedding")
        XCTAssertNil(lone.captureDate)
        // The ledger still records that the twin had no row of its own.
        let noPriorRows = try scalar(
            """
            SELECT COUNT(*) FROM ReviewOverrideBatchItems
            WHERE batch_id = '\(id.uuidString)' AND source_path = '/source/twin_b.jpg'
              AND prior_capture_date IS NULL AND prior_bucket_tz_offset IS NULL
              AND prior_conflict_accepted = 0 AND prior_batch_id IS NULL
            """
        )
        XCTAssertEqual(noPriorRows, 1)
    }

    // AGENTS-INVARIANT: 36
    func testApplyCarriesTheFallbackEventNameToEveryTwinWhateverTheOrder() throws {
        for order in [["a", "b", "c"], ["c", "b", "a"], ["b", "a", "c"]] {
            database.close()
            database = try OrganizerDatabase(url: temporaryDirectoryURL.appendingPathComponent("order-\(order.joined()).db"))
            try saveTwinEventName("Wedding", suffix: "a")

            try apply(entries: order.map { twin($0) })

            for suffix in ["a", "b", "c"] {
                let row = try XCTUnwrap(loadTwin(suffix), "\(order) \(suffix)")
                XCTAssertEqual(row.eventName, "Wedding", "\(order) \(suffix)")
                XCTAssertNotNil(row.captureDate, "\(order) \(suffix)")
            }
        }
    }

    // AGENTS-INVARIANT: 36
    func testApplyRecordsTheIdentityFallbackRowAsTheTwinsPriorState() throws {
        // The lone row has a hand-made date; its identical twin has no row and the planner gives it that date.
        let handMade = baseDate.addingTimeInterval(-86_400)
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity(1),
                sourcePath: "/source/twin_a.jpg",
                captureDate: handMade,
                eventName: "Wedding",
                bucketTimeZoneOffsetSeconds: 3_600
            )
        )
        let id = UUID()

        try apply(id, entries: [twin("b")])

        XCTAssertEqual(try XCTUnwrap(loadTwin("b")).eventName, "Wedding")
        let recorded = try scalar(
            """
            SELECT COUNT(*) FROM ReviewOverrideBatchItems
            WHERE batch_id = '\(id.uuidString)' AND source_path = '/source/twin_b.jpg'
              AND prior_capture_date = \(handMade.timeIntervalSince1970) AND prior_bucket_tz_offset = 3600
              AND prior_batch_id IS NULL
            """
        )
        XCTAssertEqual(recorded, 1)
        // The lone row itself is untouched.
        XCTAssertEqual(try XCTUnwrap(loadTwin("a")).captureDate, handMade)
    }

    // AGENTS-INVARIANT: 36
    func testUndoDeletesTheRowItMadeForATwinThatHadNoneOfItsOwn() throws {
        let handMade = baseDate.addingTimeInterval(-86_400)
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity(1),
                sourcePath: "/source/twin_a.jpg",
                captureDate: handMade,
                eventName: "Wedding",
                bucketTimeZoneOffsetSeconds: 3_600
            )
        )
        let id = UUID()
        try apply(id, entries: [twin("b")])

        let result = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate.addingTimeInterval(60))

        // The twin goes back to having no row, so the identity's lone row reaches every copy again.
        XCTAssertEqual(result, ReviewOverrideBatchUndoResult(restored: 0, removed: 1, keptBecauseChanged: 0))
        XCTAssertNil(try loadTwin("b"))
        let lone = try XCTUnwrap(loadTwin("a"))
        XCTAssertEqual(lone.captureDate, handMade)
        XCTAssertEqual(lone.bucketTimeZoneOffsetSeconds, 3_600)
        XCTAssertEqual(lone.eventName, "Wedding")
    }

    // AGENTS-INVARIANT: 36
    func testUndoKeepsATwinsRowWhenAnEventNameWasGivenToItSinceTheBatch() throws {
        try saveTwinEventName("Wedding", suffix: "a")
        let id = UUID()
        try apply(id, entries: [twin("b")])
        // The user names the twin's event after the batch, keeping the batch date.
        var named = try XCTUnwrap(loadTwin("b"))
        named.eventName = "Reception"
        try database.saveReviewOverride(named)

        let result = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate.addingTimeInterval(60))

        // Something of the user's remains in the row, so it stays with the date put back.
        XCTAssertEqual(result, ReviewOverrideBatchUndoResult(restored: 1, removed: 0, keptBecauseChanged: 0))
        let row = try XCTUnwrap(loadTwin("b"))
        XCTAssertEqual(row.eventName, "Reception")
        XCTAssertNil(row.captureDate)
    }

    func testApplyDoesNotInheritAnEventNameWhenTwoRowsShareTheIdentity() throws {
        // Two rows with this identity: the planner applies neither to a third copy, so neither may be inherited.
        try saveTwinEventName("Wedding", suffix: "a")
        try saveTwinEventName("Party", suffix: "b")

        try apply(entries: [twin("c")])

        XCTAssertNil(try XCTUnwrap(loadTwin("c")).eventName)
    }

    // AGENTS-INVARIANT: 36
    func testUndoOfATwinsInheritedEventNameLeavesOnlyTheLoneRow() throws {
        try saveTwinEventName("Wedding", suffix: "a")
        let id = UUID()
        try apply(id, entries: [twin("b")])

        let result = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate.addingTimeInterval(60))

        XCTAssertEqual(result, ReviewOverrideBatchUndoResult(restored: 0, removed: 1, keptBecauseChanged: 0))
        XCTAssertNil(try loadTwin("b"))
        XCTAssertEqual(try XCTUnwrap(loadTwin("a")).eventName, "Wedding")
    }

    func testUndoRecognisesARowRestoredWithoutABatchID() throws {
        let id = UUID()
        try apply(id, entries: [entry(1, offset: 3_600)])
        // Per-item undo rewrites the row with the same date and offset but no batch id.
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity(1),
                sourcePath: path(1),
                captureDate: entry(1).captureDate,
                bucketTimeZoneOffsetSeconds: 3_600
            )
        )
        XCTAssertNil(try load(1)?.batchID)

        let result = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate.addingTimeInterval(60))

        XCTAssertEqual(result, ReviewOverrideBatchUndoResult(restored: 0, removed: 1, keptBecauseChanged: 0))
        XCTAssertNil(try load(1))
    }

    func testUndoLeavesARowOwnedByALaterBatch() throws {
        let first = UUID()
        let second = UUID()
        try apply(first, entries: [entry(1)], createdAt: baseDate)
        let laterDate = baseDate.addingTimeInterval(3_600)
        try apply(second, entries: [entry(1, date: laterDate)], createdAt: baseDate.addingTimeInterval(10))

        let result = try database.undoReviewOverrideBatch(id: first, undoneAt: baseDate.addingTimeInterval(60))
        XCTAssertEqual(result, ReviewOverrideBatchUndoResult(restored: 0, removed: 0, keptBecauseChanged: 1))
        let held = try XCTUnwrap(load(1))
        XCTAssertEqual(held.batchID, second)
        XCTAssertEqual(held.captureDate, laterDate)

        // The later batch still unwinds to what the first batch wrote.
        let secondResult = try database.undoReviewOverrideBatch(id: second, undoneAt: baseDate.addingTimeInterval(61))
        XCTAssertEqual(secondResult, ReviewOverrideBatchUndoResult(restored: 1, removed: 0, keptBecauseChanged: 0))
        let unwound = try XCTUnwrap(load(1))
        XCTAssertEqual(unwound.captureDate, entry(1).captureDate)
        XCTAssertEqual(unwound.batchID, first)
    }

    func testUndoOfAnUndoneOrUnknownBatchThrowsNotUndoable() throws {
        let id = UUID()
        try apply(id, entries: [entry(1)])
        _ = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate.addingTimeInterval(60))

        XCTAssertThrowsError(try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate.addingTimeInterval(61))) { error in
            XCTAssertEqual(error as? ReviewOverrideBatchError, .notUndoable)
        }
        XCTAssertThrowsError(try database.undoReviewOverrideBatch(id: UUID(), undoneAt: baseDate)) { error in
            XCTAssertEqual(error as? ReviewOverrideBatchError, .notUndoable)
        }
    }

    func testUndoCountsRestoredRemovedAndKept() throws {
        let handDate = baseDate.addingTimeInterval(-86_400)
        try database.saveReviewOverride(
            ReviewOverride(identity: identity(2), sourcePath: path(2), captureDate: handDate)
        )
        let id = UUID()
        try apply(id, entries: [entry(1), entry(2), entry(3), entry(4)])
        // 3: edited by hand to another date. 4: deleted by hand.
        try database.saveReviewOverride(
            ReviewOverride(identity: identity(3), sourcePath: path(3), captureDate: baseDate.addingTimeInterval(9_999))
        )
        try database.deleteReviewOverride(identity: identity(4), sourcePath: path(4))

        let result = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate.addingTimeInterval(60))

        XCTAssertEqual(result, ReviewOverrideBatchUndoResult(restored: 1, removed: 1, keptBecauseChanged: 2))
        XCTAssertNil(try load(1))
        XCTAssertEqual(try load(2)?.captureDate, handDate)
        XCTAssertEqual(try load(3)?.captureDate, baseDate.addingTimeInterval(9_999))
        XCTAssertNil(try load(4))
    }

    // MARK: - Ledger

    func testLoadBatchesReturnsNewestFirstAndSkipsUndone() throws {
        let oldest = UUID(), middle = UUID(), newest = UUID()
        try apply(oldest, entries: [entry(1)], createdAt: baseDate)
        try apply(newest, entries: [entry(3)], createdAt: baseDate.addingTimeInterval(200))
        try apply(middle, entries: [entry(2)], createdAt: baseDate.addingTimeInterval(100))

        XCTAssertEqual(try database.loadReviewOverrideBatches().map(\.id), [newest, middle, oldest])

        _ = try database.undoReviewOverrideBatch(id: middle, undoneAt: baseDate.addingTimeInterval(300))
        let remaining = try database.loadReviewOverrideBatches()
        XCTAssertEqual(remaining.map(\.id), [newest, oldest])
        XCTAssertEqual(remaining.first?.itemCount, 1)
        XCTAssertEqual(remaining.first?.kind, "shift")
        XCTAssertNil(remaining.first?.undoneAt)
    }

    func testPruneKeepsTheNewestBatchesAndDeletesTheirItems() throws {
        var ids: [UUID] = []
        for number in 1...5 {
            let id = UUID()
            ids.append(id)
            try apply(id, entries: [entry(number), entry(number + 10)], createdAt: baseDate.addingTimeInterval(TimeInterval(number)))
        }

        try database.pruneReviewOverrideBatches(keepNewest: 2)

        XCTAssertEqual(try database.loadReviewOverrideBatches().map(\.id), [ids[4], ids[3]])
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM ReviewOverrideBatches"), 2)
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM ReviewOverrideBatchItems"), 4)
        XCTAssertNil(try itemRow(batch: ids[0], number: 1))
        XCTAssertNotNil(try itemRow(batch: ids[4], number: 5))
        // The overrides themselves are not touched by pruning.
        XCTAssertEqual(try database.loadReviewOverrides().count, 10)

        try database.pruneReviewOverrideBatches(keepNewest: 20)
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM ReviewOverrideBatches"), 2)
    }

    // AGENTS-INVARIANT: 36
    func testPruneNeverDropsAStillAppliedBatchForTheSakeOfUndoneOnes() throws {
        // One batch stays applied; undo and redo then leave many undone records, each redo a new batch.
        let applied = UUID()
        try apply(applied, entries: [entry(1)], createdAt: baseDate)
        var undone: [UUID] = []
        for number in 1...4 {
            let id = UUID()
            undone.append(id)
            try apply(id, entries: [entry(number + 20)], createdAt: baseDate.addingTimeInterval(TimeInterval(number * 10)))
            _ = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate.addingTimeInterval(TimeInterval(number * 10 + 5)))
        }

        try database.pruneReviewOverrideBatches(keepNewest: 2)

        XCTAssertEqual(try database.loadReviewOverrideBatches().map(\.id), [applied], "the applied batch can still be undone")
        XCTAssertNotNil(try itemRow(batch: applied, number: 1))
        // Only the newest two undone records are kept.
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM ReviewOverrideBatches WHERE undone_at IS NOT NULL"), 2)
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM ReviewOverrideBatches"), 3)
        XCTAssertNil(try itemRow(batch: undone[0], number: 21))
        XCTAssertNotNil(try itemRow(batch: undone[3], number: 24))
    }

    // MARK: - Hand-made rows and loading

    func testHandSavedOverrideWritesNoBatchIDAndNoOffset() throws {
        try apply(UUID(), entries: [entry(1, offset: 18_000)])
        XCTAssertNotNil(try load(1)?.batchID)

        try database.saveReviewOverride(
            ReviewOverride(identity: identity(1), sourcePath: path(1), captureDate: baseDate.addingTimeInterval(42))
        )

        let row = try XCTUnwrap(load(1))
        XCTAssertNil(row.batchID)
        XCTAssertNil(row.bucketTimeZoneOffsetSeconds)
        let dump = try dumpTables()["ReviewOverrides"] ?? []
        XCTAssertEqual(dump.count, 1)
        // Columns 6 and 7 are batch_id and bucket_tz_offset: both NULL.
        XCTAssertEqual(Array(dump[0][6...7]), ["NULL", "NULL"])
        XCTAssertEqual(dump[0][9], "0")
    }

    func testLoadOverridesReturnsBatchIDAndOffset() throws {
        let id = UUID()
        try apply(id, entries: [entry(1, offset: -14_400), entry(2)])
        try database.saveReviewOverride(
            ReviewOverride(identity: identity(3), sourcePath: path(3), eventName: "Plain")
        )

        let all = try database.loadReviewOverrides()
        XCTAssertEqual(all.count, 3)
        let byPath = Dictionary(uniqueKeysWithValues: all.map { ($0.sourcePath, $0) })
        XCTAssertEqual(byPath[path(1)]?.batchID, id)
        XCTAssertEqual(byPath[path(1)]?.bucketTimeZoneOffsetSeconds, -14_400)
        XCTAssertEqual(byPath[path(2)]?.batchID, id)
        XCTAssertNil(byPath[path(2)]?.bucketTimeZoneOffsetSeconds)
        XCTAssertNil(byPath[path(3)]?.batchID)
        XCTAssertNil(byPath[path(3)]?.bucketTimeZoneOffsetSeconds)

        let single = try XCTUnwrap(load(1))
        XCTAssertEqual(single.batchID, id)
        XCTAssertEqual(single.bucketTimeZoneOffsetSeconds, -14_400)
        XCTAssertEqual(single, byPath[path(1)])
    }

    func testBatchErrorsCarryNoSQLiteText() throws {
        let id = UUID()
        try apply(id, entries: [entry(1)])
        _ = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate)

        var thrown: [Error] = []
        do { _ = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate) } catch { thrown.append(error) }
        let tooMany = (0...200_000).map { _ in entry(1) }
        do { _ = try apply(UUID(), entries: tooMany) } catch { thrown.append(error) }

        XCTAssertEqual(thrown.count, 2)
        XCTAssertEqual(thrown.first as? ReviewOverrideBatchError, .notUndoable)
        XCTAssertEqual(thrown.last as? ReviewOverrideBatchError, .tooManyEntries)
        for error in thrown {
            for text in [String(describing: error), error.localizedDescription, String(reflecting: error)] {
                XCTAssertFalse(text.localizedCaseInsensitiveContains("sqlite"), text)
            }
        }
        // The oversized request changed nothing.
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM ReviewOverrideBatches"), 1)
    }

    // AGENTS-INVARIANT: 36
    func testUndoRestoresDateConflictAcceptedSourceForTakeoutAndOtherConflicts() throws {
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity(1),
                sourcePath: path(1),
                dateConflictAccepted: true,
                dateConflictAcceptedSource: .takeoutMetadata
            )
        )
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity(2),
                sourcePath: path(2),
                dateConflictAccepted: true,
                dateConflictAcceptedSource: .filename
            )
        )

        let id = UUID()
        try apply(id, entries: [entry(1), entry(2)])

        let applied1 = try XCTUnwrap(load(1))
        XCTAssertFalse(applied1.dateConflictAccepted)
        XCTAssertNil(applied1.dateConflictAcceptedSource)

        let undo = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate.addingTimeInterval(60))
        XCTAssertEqual(undo, ReviewOverrideBatchUndoResult(restored: 2, removed: 0, keptBecauseChanged: 0))

        let takeoutAlt = DateReviewAlternative(
            date: baseDate.addingTimeInterval(-3_600),
            source: .takeoutMetadata
        )
        let filenameAlt = DateReviewAlternative(
            date: baseDate.addingTimeInterval(-7_200),
            source: .filename
        )

        let restored1 = try XCTUnwrap(load(1))
        XCTAssertTrue(restored1.dateConflictAccepted)
        XCTAssertEqual(restored1.dateConflictAcceptedSource, .takeoutMetadata)
        XCTAssertTrue(restored1.keepsChosenDate(against: takeoutAlt))
        XCTAssertFalse(restored1.keepsChosenDate(against: filenameAlt))

        let restored2 = try XCTUnwrap(load(2))
        XCTAssertTrue(restored2.dateConflictAccepted)
        XCTAssertEqual(restored2.dateConflictAcceptedSource, .filename)
        XCTAssertTrue(restored2.keepsChosenDate(against: filenameAlt))
        XCTAssertFalse(restored2.keepsChosenDate(against: takeoutAlt))
    }

    // AGENTS-INVARIANT: 36
    func testUndoPreservesLegacyNullConflictSourceAndSkipsManuallyEditedConflictRow() throws {
        // Row 1: legacy kept-date decision with nil source (must stay nil across apply/undo).
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity(1),
                sourcePath: path(1),
                dateConflictAccepted: true,
                dateConflictAcceptedSource: nil
            )
        )
        // Row 2: Takeout conflict accepted, then manually re-dated after batch (undo must leave manual edit alone).
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity(2),
                sourcePath: path(2),
                dateConflictAccepted: true,
                dateConflictAcceptedSource: .takeoutMetadata
            )
        )
        // Row 3: lone identity row with Takeout conflict; twin path inherits it during batch.
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity(3),
                sourcePath: path(3),
                dateConflictAccepted: true,
                dateConflictAcceptedSource: .takeoutMetadata
            )
        )

        let twinPath = "/src/twin-3.jpg"
        let id = UUID()
        try apply(id, entries: [
            entry(1),
            entry(2),
            ReviewOverrideBatchEntry(
                identity: identity(3),
                sourcePath: twinPath,
                captureDate: baseDate.addingTimeInterval(3_600),
                bucketTimeZoneOffsetSeconds: nil
            ),
        ])

        // Manually edit row 2 after batch so batch no longer owns it.
        let manualDate = baseDate.addingTimeInterval(86_400)
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity(2),
                sourcePath: path(2),
                captureDate: manualDate
            )
        )

        let undo = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate.addingTimeInterval(120))
        XCTAssertEqual(undo, ReviewOverrideBatchUndoResult(restored: 1, removed: 1, keptBecauseChanged: 1))

        // Row 1 restored with legacy nil source.
        let restored1 = try XCTUnwrap(load(1))
        XCTAssertTrue(restored1.dateConflictAccepted)
        XCTAssertNil(restored1.dateConflictAcceptedSource)

        // Row 2 kept manual edit untouched (negative case: undo must not clobber post-batch manual edit).
        let kept2 = try XCTUnwrap(load(2))
        XCTAssertEqual(kept2.captureDate, manualDate)
        XCTAssertFalse(kept2.dateConflictAccepted)
        XCTAssertNil(kept2.dateConflictAcceptedSource)

        // Twin row deleted; original lone identity row untouched with Takeout source intact.
        XCTAssertNil(try database.loadReviewOverride(identity: identity(3), sourcePath: twinPath))
        let original3 = try XCTUnwrap(load(3))
        XCTAssertTrue(original3.dateConflictAccepted)
        XCTAssertEqual(original3.dateConflictAcceptedSource, .takeoutMetadata)
    }
}

extension ChronoframeCoreReviewOverrideBatchTests {
    // AGENTS-INVARIANT: 38
    func testBatchUndoRestoresTakeoutScopeWithoutInheritingItForTwins() throws {
        let date = Date(timeIntervalSince1970: 1_500_000_000)
        try database.saveReviewOverride(
            ReviewOverride(identity: identity(1), sourcePath: path(1), captureDate: date, dateIsItemSpecific: true)
        )
        let id = UUID()
        let twin = ReviewOverrideBatchEntry(
            identity: identity(1), sourcePath: "/source/twin.jpg",
            captureDate: baseDate, bucketTimeZoneOffsetSeconds: nil
        )
        try apply(id, entries: [entry(1), twin])
        let result = try database.undoReviewOverrideBatch(id: id, undoneAt: baseDate)
        XCTAssertEqual(result.restored, 1)
        XCTAssertEqual(result.removed, 1)
        let restored = try XCTUnwrap(load(1))
        XCTAssertEqual(restored.captureDate, date)
        XCTAssertTrue(restored.dateIsItemSpecific)
        XCTAssertNil(try database.loadReviewOverride(identity: identity(1), sourcePath: twin.sourcePath))
    }
}
