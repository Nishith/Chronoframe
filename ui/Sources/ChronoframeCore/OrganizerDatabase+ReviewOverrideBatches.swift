import Foundation
import SQLite3

/// One item a camera-clock batch writes: the capture date (and the UTC offset
/// it buckets under) the item's review override receives.
public struct ReviewOverrideBatchEntry: Equatable, Sendable {
    public let identity: FileIdentity
    public let sourcePath: String
    public let captureDate: Date
    public let bucketTimeZoneOffsetSeconds: Int?

    public init(
        identity: FileIdentity,
        sourcePath: String,
        captureDate: Date,
        bucketTimeZoneOffsetSeconds: Int?
    ) {
        self.identity = identity
        self.sourcePath = sourcePath
        self.captureDate = captureDate
        self.bucketTimeZoneOffsetSeconds = bucketTimeZoneOffsetSeconds
    }
}

public struct ReviewOverrideBatchRecord: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let createdAt: Date
    public let kind: String
    public let detail: String
    public let itemCount: Int
    public let undoneAt: Date?
}

public struct ReviewOverrideBatchUndoResult: Equatable, Sendable {
    /// Rows whose date fields went back to their prior values.
    public let restored: Int
    /// Rows the batch created that held nothing else, now deleted.
    public let removed: Int
    /// Rows left alone because they no longer hold what the batch wrote.
    public let keptBecauseChanged: Int
}

/// Plain errors for the batch ledger. They carry no database text.
public enum ReviewOverrideBatchError: Error, Equatable, Sendable {
    /// The batch does not exist or was already undone.
    case notUndoable
    /// A batch is limited to `OrganizerDatabase.maxReviewOverrideBatchEntries` entries.
    case tooManyEntries
}

extension OrganizerDatabase {
    static let maxReviewOverrideBatchEntries = 200_000

    /// Creates the two batch-ledger tables. Run by `initializeSchema` and by
    /// migration 5; both statements are idempotent.
    static func createReviewOverrideBatchTables(in database: OrganizerDatabase) throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS ReviewOverrideBatches (
                batch_id TEXT PRIMARY KEY,
                created_at REAL NOT NULL,
                kind TEXT NOT NULL,
                detail TEXT NOT NULL,
                item_count INTEGER NOT NULL,
                undone_at REAL
            );
            """
        )
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS ReviewOverrideBatchItems (
                batch_id TEXT NOT NULL,
                identity TEXT NOT NULL,
                source_path TEXT NOT NULL,
                written_capture_date REAL NOT NULL,
                written_bucket_tz_offset INTEGER,
                prior_capture_date REAL,
                prior_bucket_tz_offset INTEGER,
                prior_conflict_accepted INTEGER NOT NULL DEFAULT 0,
                prior_batch_id TEXT,
                prior_inherited INTEGER NOT NULL DEFAULT 0,
                prior_event_name TEXT,
                prior_conflict_accepted_source TEXT,
                prior_date_is_item_specific INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (batch_id, identity, source_path)
            );
            """
        )
        // Added after the table first shipped on the feature branch; idempotent.
        for statement in [
            "ALTER TABLE ReviewOverrideBatchItems ADD COLUMN prior_inherited INTEGER NOT NULL DEFAULT 0",
            "ALTER TABLE ReviewOverrideBatchItems ADD COLUMN prior_event_name TEXT",
            "ALTER TABLE ReviewOverrideBatchItems ADD COLUMN prior_conflict_accepted_source TEXT",
            "ALTER TABLE ReviewOverrideBatchItems ADD COLUMN prior_date_is_item_specific INTEGER NOT NULL DEFAULT 0",
        ] {
            do { try database.execute(statement) }
            catch let error as OrganizerDatabaseError where error.isDuplicateColumnName { continue }
        }
    }

    // MARK: - Apply

    /// Writes one override per entry and records what each row held before,
    /// all in one transaction. Any failure rolls everything back.
    public func applyReviewOverrideBatch(
        id: UUID,
        kind: String,
        detail: String,
        createdAt: Date,
        entries: [ReviewOverrideBatchEntry]
    ) throws -> ReviewOverrideBatchRecord {
        try applyReviewOverrideBatch(
            id: id,
            kind: kind,
            detail: detail,
            createdAt: createdAt,
            entries: entries,
            afterEntry: nil
        )
    }

    /// `afterEntry` is called with the number of entries written so far, inside
    /// the transaction; tests use it to inject a failure.
    func applyReviewOverrideBatch(
        id: UUID,
        kind: String,
        detail: String,
        createdAt: Date,
        entries: [ReviewOverrideBatchEntry],
        afterEntry: ((Int) throws -> Void)?
    ) throws -> ReviewOverrideBatchRecord {
        guard entries.count <= Self.maxReviewOverrideBatchEntries else {
            throw ReviewOverrideBatchError.tooManyEntries
        }

        try execute("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let batchID = id.uuidString
            let itemStatement = try prepare(
                """
                INSERT INTO ReviewOverrideBatchItems
                (batch_id, identity, source_path, written_capture_date, written_bucket_tz_offset,
                 prior_capture_date, prior_bucket_tz_offset, prior_conflict_accepted, prior_batch_id,
                 prior_inherited, prior_event_name, prior_conflict_accepted_source, prior_date_is_item_specific)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """
            )
            defer { sqlite3_finalize(itemStatement) }
            let overrideStatement = try prepare(
                """
                REPLACE INTO ReviewOverrides
                (identity, source_path, capture_date, event_name, updated_at, date_conflict_accepted, batch_id, bucket_tz_offset, date_conflict_accepted_source)
                VALUES (?, ?, ?, ?, ?, 0, ?, ?, NULL)
                """
            )
            defer { sqlite3_finalize(overrideStatement) }

            // The planner gives an identical file the one override that has its
            // identity (DryRunPlanner.identityOnlyOverride), so a path with no row
            // of its own effectively holds that row. Read before any write so the
            // order of entries cannot matter.
            let identityFallbackRows: [FileIdentity: OverrideRow] = Dictionary(
                grouping: try loadReviewOverrides(),
                by: { $0.identity }
            ).compactMapValues { rows in
                guard rows.count == 1, let row = rows.first, !row.dateIsItemSpecific else { return nil }
                return OverrideRow(
                    captureDate: row.captureDate,
                    bucketTimeZoneOffsetSeconds: row.bucketTimeZoneOffsetSeconds,
                    eventName: row.eventName,
                    dateConflictAccepted: row.dateConflictAccepted,
                    dateConflictAcceptedSource: row.dateConflictAcceptedSource?.rawValue,
                    dateIsItemSpecific: row.dateIsItemSpecific,
                    batchID: nil
                )
            }

            var written = 0
            for entry in entries {
                let ownRow = try readOverrideRow(identity: entry.identity, sourcePath: entry.sourcePath)
                // A prior taken from the identity's lone row is inherited: undo deletes the row
                // this batch creates for the path rather than leaving a second row behind.
                let inherited = ownRow == nil ? identityFallbackRows[entry.identity] : nil
                let prior = ownRow ?? inherited

                sqlite3_reset(itemStatement)
                sqlite3_clear_bindings(itemStatement)
                sqlite3_bind_text(itemStatement, 1, batchID, -1, Self.sqliteTransient)
                sqlite3_bind_text(itemStatement, 2, entry.identity.rawValue, -1, Self.sqliteTransient)
                sqlite3_bind_text(itemStatement, 3, entry.sourcePath, -1, Self.sqliteTransient)
                sqlite3_bind_double(itemStatement, 4, entry.captureDate.timeIntervalSince1970)
                Self.bindOptionalInt(itemStatement, 5, entry.bucketTimeZoneOffsetSeconds)
                Self.bindOptionalDouble(itemStatement, 6, prior?.captureDate)
                Self.bindOptionalInt(itemStatement, 7, prior?.bucketTimeZoneOffsetSeconds)
                sqlite3_bind_int(itemStatement, 8, (prior?.dateConflictAccepted ?? false) ? 1 : 0)
                Self.bindOptionalText(itemStatement, 9, prior?.batchID)
                sqlite3_bind_int(itemStatement, 10, inherited == nil ? 0 : 1)
                Self.bindOptionalText(itemStatement, 11, inherited?.eventName)
                Self.bindOptionalText(itemStatement, 12, prior?.dateConflictAcceptedSource)
                sqlite3_bind_int(itemStatement, 13, prior?.dateIsItemSpecific == true ? 1 : 0)
                guard sqlite3_step(itemStatement) == SQLITE_DONE else {
                    throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
                }

                sqlite3_reset(overrideStatement)
                sqlite3_clear_bindings(overrideStatement)
                sqlite3_bind_text(overrideStatement, 1, entry.identity.rawValue, -1, Self.sqliteTransient)
                sqlite3_bind_text(overrideStatement, 2, entry.sourcePath, -1, Self.sqliteTransient)
                sqlite3_bind_double(overrideStatement, 3, entry.captureDate.timeIntervalSince1970)
                Self.bindOptionalText(overrideStatement, 4, prior?.eventName)
                sqlite3_bind_double(overrideStatement, 5, createdAt.timeIntervalSince1970)
                sqlite3_bind_text(overrideStatement, 6, batchID, -1, Self.sqliteTransient)
                Self.bindOptionalInt(overrideStatement, 7, entry.bucketTimeZoneOffsetSeconds)
                guard sqlite3_step(overrideStatement) == SQLITE_DONE else {
                    throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
                }

                written += 1
                try afterEntry?(written)
            }

            let batchStatement = try prepare(
                """
                INSERT INTO ReviewOverrideBatches (batch_id, created_at, kind, detail, item_count, undone_at)
                VALUES (?, ?, ?, ?, ?, NULL)
                """
            )
            defer { sqlite3_finalize(batchStatement) }
            sqlite3_bind_text(batchStatement, 1, batchID, -1, Self.sqliteTransient)
            sqlite3_bind_double(batchStatement, 2, createdAt.timeIntervalSince1970)
            sqlite3_bind_text(batchStatement, 3, kind, -1, Self.sqliteTransient)
            sqlite3_bind_text(batchStatement, 4, detail, -1, Self.sqliteTransient)
            sqlite3_bind_int64(batchStatement, 5, Int64(entries.count))
            guard sqlite3_step(batchStatement) == SQLITE_DONE else {
                throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
            }

            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }

        return ReviewOverrideBatchRecord(
            id: id,
            createdAt: createdAt,
            kind: kind,
            detail: detail,
            itemCount: entries.count,
            undoneAt: nil
        )
    }

    // MARK: - Undo

    /// Puts back what the batch replaced, for every row that still holds what
    /// the batch wrote. Rows changed since are left alone and counted. Never
    /// reads or writes a source file.
    public func undoReviewOverrideBatch(id: UUID, undoneAt: Date) throws -> ReviewOverrideBatchUndoResult {
        var restored = 0
        var removed = 0
        var kept = 0

        try execute("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let batchID = id.uuidString

            let existsStatement = try prepare(
                "SELECT COUNT(*) FROM ReviewOverrideBatches WHERE batch_id = ? AND undone_at IS NULL"
            )
            defer { sqlite3_finalize(existsStatement) }
            sqlite3_bind_text(existsStatement, 1, batchID, -1, Self.sqliteTransient)
            guard sqlite3_step(existsStatement) == SQLITE_ROW else {
                throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
            }
            guard sqlite3_column_int64(existsStatement, 0) == 1 else {
                throw ReviewOverrideBatchError.notUndoable
            }

            let items = try loadBatchItems(batchID: batchID)
            for item in items {
                guard let current = try readOverrideRow(identity: item.identity, sourcePath: item.sourcePath) else {
                    kept += 1
                    continue
                }

                let ownedByID = current.batchID == batchID
                let ownedByValue: Bool = {
                    guard current.batchID == nil, let currentDate = current.captureDate else { return false }
                    return abs(currentDate.timeIntervalSince1970 - item.writtenCaptureDate) < 0.5
                        && current.bucketTimeZoneOffsetSeconds == item.writtenBucketTimeZoneOffsetSeconds
                }()
                guard ownedByID || ownedByValue else {
                    kept += 1
                    continue
                }

                let priorDate = item.priorCaptureDate
                // A row the batch created for a path that only inherited its identity's lone row holds
                // nothing of its own while its event name is still the inherited one and no conflict was
                // accepted on it since: delete it, so the identity is back to one row.
                let inheritedOnly = item.priorInherited
                    && current.eventName == item.priorEventName
                    && !current.dateConflictAccepted
                if inheritedOnly || (priorDate == nil && current.eventName == nil && !item.priorConflictAccepted) {
                    try deleteReviewOverride(identity: item.identity, sourcePath: item.sourcePath)
                    removed += 1
                    continue
                }

                let statement = try prepare(
                    """
                    REPLACE INTO ReviewOverrides
                    (identity, source_path, capture_date, event_name, updated_at, date_conflict_accepted, batch_id, bucket_tz_offset, date_conflict_accepted_source, date_is_item_specific)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """
                )
                defer { sqlite3_finalize(statement) }
                sqlite3_bind_text(statement, 1, item.identity.rawValue, -1, Self.sqliteTransient)
                sqlite3_bind_text(statement, 2, item.sourcePath, -1, Self.sqliteTransient)
                Self.bindOptionalDouble(statement, 3, priorDate)
                Self.bindOptionalText(statement, 4, current.eventName)
                sqlite3_bind_double(statement, 5, undoneAt.timeIntervalSince1970)
                sqlite3_bind_int(statement, 6, item.priorConflictAccepted ? 1 : 0)
                Self.bindOptionalText(statement, 7, item.priorBatchID)
                Self.bindOptionalInt(statement, 8, item.priorBucketTimeZoneOffsetSeconds)
                Self.bindOptionalText(statement, 9, item.priorConflictAccepted ? item.priorConflictAcceptedSource : nil)
                sqlite3_bind_int(statement, 10, item.priorDateIsItemSpecific ? 1 : 0)
                guard sqlite3_step(statement) == SQLITE_DONE else {
                    throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
                }
                restored += 1
            }

            let doneStatement = try prepare("UPDATE ReviewOverrideBatches SET undone_at = ? WHERE batch_id = ?")
            defer { sqlite3_finalize(doneStatement) }
            sqlite3_bind_double(doneStatement, 1, undoneAt.timeIntervalSince1970)
            sqlite3_bind_text(doneStatement, 2, batchID, -1, Self.sqliteTransient)
            guard sqlite3_step(doneStatement) == SQLITE_DONE else {
                throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
            }

            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }

        return ReviewOverrideBatchUndoResult(restored: restored, removed: removed, keptBecauseChanged: kept)
    }

    // MARK: - Ledger

    /// Batches that have not been undone, newest first.
    public func loadReviewOverrideBatches() throws -> [ReviewOverrideBatchRecord] {
        let statement = try prepare(
            """
            SELECT batch_id, created_at, kind, detail, item_count, undone_at
            FROM ReviewOverrideBatches WHERE undone_at IS NULL
            ORDER BY created_at DESC, rowid DESC
            """
        )
        defer { sqlite3_finalize(statement) }

        var records: [ReviewOverrideBatchRecord] = []
        while true {
            let stepResult = sqlite3_step(statement)
            if stepResult == SQLITE_DONE { break }
            guard stepResult == SQLITE_ROW else {
                throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
            }
            guard let id = Self.sqliteString(statement, column: 0).flatMap({ UUID(uuidString: $0) }) else {
                continue
            }
            records.append(
                ReviewOverrideBatchRecord(
                    id: id,
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                    kind: Self.sqliteString(statement, column: 2) ?? "",
                    detail: Self.sqliteString(statement, column: 3) ?? "",
                    itemCount: Int(sqlite3_column_int64(statement, 4)),
                    undoneAt: sqlite3_column_type(statement, 5) == SQLITE_NULL
                        ? nil
                        : Date(timeIntervalSince1970: sqlite3_column_double(statement, 5))
                )
            )
        }
        return records
    }

    /// Deletes the batch records, and their items, beyond the newest `keepNewest`
    /// of each kind: batches not yet undone and batches already undone are
    /// counted separately, so the undone records that every Undo and Redo leaves
    /// behind never push a batch that can still be undone out of the ledger.
    /// Overrides keep their `batch_id`, which then names nothing.
    public func pruneReviewOverrideBatches(keepNewest: Int) throws {
        let keep = max(0, keepNewest)
        try execute("BEGIN IMMEDIATE TRANSACTION;")
        do {
            func stale(undone: Bool) -> String {
                """
                SELECT batch_id FROM ReviewOverrideBatches
                WHERE undone_at IS \(undone ? "NOT NULL" : "NULL")
                ORDER BY created_at DESC, rowid DESC LIMIT -1 OFFSET \(keep)
                """
            }
            for undone in [false, true] {
                try execute("DELETE FROM ReviewOverrideBatchItems WHERE batch_id IN (\(stale(undone: undone)))")
                try execute("DELETE FROM ReviewOverrideBatches WHERE batch_id IN (\(stale(undone: undone)))")
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    // MARK: - Private helpers

    private struct OverrideRow {
        var captureDate: Date?
        var bucketTimeZoneOffsetSeconds: Int?
        var eventName: String?
        var dateConflictAccepted: Bool
        var dateConflictAcceptedSource: String?
        var dateIsItemSpecific: Bool
        var batchID: String?
    }

    private struct BatchItem {
        var identity: FileIdentity
        var sourcePath: String
        var writtenCaptureDate: Double
        var writtenBucketTimeZoneOffsetSeconds: Int?
        var priorCaptureDate: Date?
        var priorBucketTimeZoneOffsetSeconds: Int?
        var priorConflictAccepted: Bool
        var priorConflictAcceptedSource: String?
        var priorDateIsItemSpecific: Bool
        var priorBatchID: String?
        var priorInherited: Bool
        var priorEventName: String?
    }

    private func readOverrideRow(identity: FileIdentity, sourcePath: String) throws -> OverrideRow? {
        let statement = try prepare(
            """
            SELECT capture_date, bucket_tz_offset, event_name, date_conflict_accepted, batch_id, date_conflict_accepted_source, date_is_item_specific
            FROM ReviewOverrides WHERE identity = ? AND source_path = ?
            """
        )
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, identity.rawValue, -1, Self.sqliteTransient)
        sqlite3_bind_text(statement, 2, sourcePath, -1, Self.sqliteTransient)

        let stepResult = sqlite3_step(statement)
        if stepResult == SQLITE_DONE { return nil }
        guard stepResult == SQLITE_ROW else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }
        return OverrideRow(
            captureDate: sqlite3_column_type(statement, 0) == SQLITE_NULL
                ? nil
                : Date(timeIntervalSince1970: sqlite3_column_double(statement, 0)),
            bucketTimeZoneOffsetSeconds: sqlite3_column_type(statement, 1) == SQLITE_NULL
                ? nil
                : Int(sqlite3_column_int64(statement, 1)),
            eventName: Self.sqliteString(statement, column: 2),
            dateConflictAccepted: sqlite3_column_int(statement, 3) != 0,
            dateConflictAcceptedSource: Self.sqliteString(statement, column: 5),
            dateIsItemSpecific: sqlite3_column_int(statement, 6) != 0,
            batchID: Self.sqliteString(statement, column: 4)
        )
    }

    private func loadBatchItems(batchID: String) throws -> [BatchItem] {
        let statement = try prepare(
            """
            SELECT identity, source_path, written_capture_date, written_bucket_tz_offset,
                   prior_capture_date, prior_bucket_tz_offset, prior_conflict_accepted, prior_batch_id,
                   prior_inherited, prior_event_name, prior_conflict_accepted_source, prior_date_is_item_specific
            FROM ReviewOverrideBatchItems WHERE batch_id = ? ORDER BY rowid
            """
        )
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, batchID, -1, Self.sqliteTransient)

        var items: [BatchItem] = []
        while true {
            let stepResult = sqlite3_step(statement)
            if stepResult == SQLITE_DONE { break }
            guard stepResult == SQLITE_ROW else {
                throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
            }
            guard
                let identityRawValue = Self.sqliteString(statement, column: 0),
                let identity = FileIdentity(rawValue: identityRawValue),
                let sourcePath = Self.sqliteString(statement, column: 1)
            else {
                throw OrganizerDatabaseError.invalidIdentity(Self.sqliteString(statement, column: 0) ?? "")
            }
            items.append(
                BatchItem(
                    identity: identity,
                    sourcePath: sourcePath,
                    writtenCaptureDate: sqlite3_column_double(statement, 2),
                    writtenBucketTimeZoneOffsetSeconds: sqlite3_column_type(statement, 3) == SQLITE_NULL
                        ? nil
                        : Int(sqlite3_column_int64(statement, 3)),
                    priorCaptureDate: sqlite3_column_type(statement, 4) == SQLITE_NULL
                        ? nil
                        : Date(timeIntervalSince1970: sqlite3_column_double(statement, 4)),
                    priorBucketTimeZoneOffsetSeconds: sqlite3_column_type(statement, 5) == SQLITE_NULL
                        ? nil
                        : Int(sqlite3_column_int64(statement, 5)),
                    priorConflictAccepted: sqlite3_column_int(statement, 6) != 0,
                    priorConflictAcceptedSource: Self.sqliteString(statement, column: 10),
                    priorDateIsItemSpecific: sqlite3_column_int(statement, 11) != 0,
                    priorBatchID: Self.sqliteString(statement, column: 7),
                    priorInherited: sqlite3_column_int(statement, 8) != 0,
                    priorEventName: Self.sqliteString(statement, column: 9)
                )
            )
        }
        return items
    }

    private static func bindOptionalInt(_ statement: OpaquePointer?, _ index: Int32, _ value: Int?) {
        if let value {
            sqlite3_bind_int64(statement, index, Int64(value))
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private static func bindOptionalDouble(_ statement: OpaquePointer?, _ index: Int32, _ value: Date?) {
        if let value {
            sqlite3_bind_double(statement, index, value.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private static func bindOptionalText(_ statement: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(statement, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }
}
