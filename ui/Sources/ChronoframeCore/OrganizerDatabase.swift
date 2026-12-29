import Foundation
import SQLite3

public enum OrganizerJournalPolicy: Sendable, Equatable { case automatic, writeAheadLog, rollbackDelete }

public enum OrganizerDatabaseError: LocalizedError, Sendable {
    case openFailed(String)
    case executionFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case invalidIdentity(String)
    case databaseClosed
    case journalModeUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case let .openFailed(message):
            return "Chronoframe could not open its transfer queue. Check that the destination drive is connected and writable, then try again. Details: \(message)"
        case let .executionFailed(message):
            return "Chronoframe could not update its transfer queue. Check that the destination drive is writable, then try again. Details: \(message)"
        case let .prepareFailed(message):
            return "Chronoframe could not prepare its transfer queue. Start a fresh preview or transfer for this destination. Details: \(message)"
        case let .stepFailed(message):
            return "Chronoframe could not read its transfer queue. Start a fresh preview or transfer for this destination. Details: \(message)"
        case let .invalidIdentity(value):
            return "Chronoframe found damaged transfer-queue data. Start a fresh preview or transfer for this destination. Details: \(value)"
        case .databaseClosed:
            return "Chronoframe lost access to its transfer queue. Try the run again."
        case .journalModeUnavailable:
            return "Chronoframe couldn't open its copy records on this network folder safely, so it didn't copy anything. Another app or Chronoframe window may be using them. Your originals were untouched."
        }
    }
}

extension OrganizerDatabaseError {
    var isDuplicateColumnName: Bool {
        guard case let .executionFailed(message) = self else { return false }
        return message.localizedCaseInsensitiveContains("duplicate column name:")
    }
}

public struct DestinationIndexSnapshot: Equatable, Sendable {
    public var pathsByIdentity: [FileIdentity: String]
    public var sequenceState: SequenceCounterState

    public init(
        pathsByIdentity: [FileIdentity: String] = [:],
        sequenceState: SequenceCounterState = SequenceCounterState()
    ) {
        self.pathsByIdentity = pathsByIdentity
        self.sequenceState = sequenceState
    }

    public static func fromCacheRecords(
        _ records: [FileCacheRecord],
        namingRules: PlannerNamingRules = .chronoframeDefault,
        destinationRoot: URL? = nil
    ) -> DestinationIndexSnapshot {
        fromRawCacheRecords(
            records.map(RawFileCacheRecord.init(cacheRecord:)),
            namingRules: namingRules,
            destinationRoot: destinationRoot
        )
    }

    public static func fromRawCacheRecords(
        _ records: [RawFileCacheRecord],
        namingRules: PlannerNamingRules = .chronoframeDefault,
        destinationRoot: URL? = nil
    ) -> DestinationIndexSnapshot {
        fromIndexedPaths(
            records
                .filter { $0.namespace == .destination }
                .map { (path: $0.path, identity: $0.parsedIdentity) },
            namingRules: namingRules,
            destinationRoot: destinationRoot
        )
    }

    static func isDuplicateDestinationPath(
        _ path: String,
        destinationRoot: URL?,
        namingRules: PlannerNamingRules
    ) -> Bool {
        let fileURL = URL(fileURLWithPath: path).standardizedFileURL
        if let destinationRoot {
            let rootPath = destinationRoot.standardizedFileURL.path
            let filePath = fileURL.path
            let prefix = rootPath == "/" ? "/" : rootPath + "/"
            let relativePath: String?
            if filePath.hasPrefix(prefix) {
                relativePath = String(filePath.dropFirst(prefix.count))
            } else {
                let resolvedRoot = destinationRoot.resolvingSymlinksInPath().standardizedFileURL.path
                let resolvedFile = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
                let resolvedPrefix = resolvedRoot == "/" ? "/" : resolvedRoot + "/"
                if resolvedFile.hasPrefix(resolvedPrefix) {
                    relativePath = String(resolvedFile.dropFirst(resolvedPrefix.count))
                } else {
                    relativePath = nil
                }
            }
            if let relativePath {
                let relativeComponents = relativePath.split(separator: "/").map(String.init)
                return relativeComponents.count >= 2 && relativeComponents.first == namingRules.duplicateDirectoryName
            }
        }
        return fileURL.deletingLastPathComponent().pathComponents.contains(namingRules.duplicateDirectoryName)
    }

    /// Upper bound for tracked destination filename sequence numbers. Allows
    /// 14–17-digit timestamp suffixes while leaving generous headroom below
    /// `Int.max` so a pathological 19-digit filename never poisons or overflows
    /// day sequence counters.
    static let maxTrackableSequence = 999_999_999_999_999_999

    static func fromIndexedPaths(
        _ records: [(path: String, identity: FileIdentity?)],
        namingRules: PlannerNamingRules = .chronoframeDefault,
        destinationRoot: URL? = nil
    ) -> DestinationIndexSnapshot {
        let filenamePattern = try? NSRegularExpression(pattern: #"^(\d{4}-\d{2}-\d{2}|Unknown)_(\d+)"#)

        var pathsByIdentity: [FileIdentity: String] = [:]
        var duplicateIdentities: Set<FileIdentity> = []
        var primaryByDate: [String: Int] = [:]
        var duplicatesByDate: [String: Int] = [:]

        for record in records {
            let isDuplicate = isDuplicateDestinationPath(
                record.path,
                destinationRoot: destinationRoot,
                namingRules: namingRules
            )
            if let identity = record.identity {
                if pathsByIdentity[identity] == nil || (!isDuplicate && duplicateIdentities.contains(identity)) {
                    pathsByIdentity[identity] = record.path
                    if isDuplicate {
                        duplicateIdentities.insert(identity)
                    } else {
                        duplicateIdentities.remove(identity)
                    }
                }
            }

            guard let filenamePattern else { continue }
            let filename = URL(fileURLWithPath: record.path).lastPathComponent
            let searchRange = NSRange(filename.startIndex..<filename.endIndex, in: filename)
            guard let match = filenamePattern.firstMatch(in: filename, range: searchRange) else { continue }

            guard
                let prefixRange = Range(match.range(at: 1), in: filename),
                let sequenceRange = Range(match.range(at: 2), in: filename),
                let sequence = Int(filename[sequenceRange]),
                sequence <= maxTrackableSequence
            else {
                continue
            }

            let dateBucket = String(filename[prefixRange]) == "Unknown"
                ? namingRules.unknownDateDirectoryName
                : String(filename[prefixRange])

            if isDuplicate {
                duplicatesByDate[dateBucket] = max(duplicatesByDate[dateBucket] ?? 0, sequence)
            } else {
                primaryByDate[dateBucket] = max(primaryByDate[dateBucket] ?? 0, sequence)
            }
        }

        return DestinationIndexSnapshot(
            pathsByIdentity: pathsByIdentity,
            sequenceState: SequenceCounterState(
                primaryByDate: primaryByDate,
                duplicatesByDate: duplicatesByDate
            )
        )
    }
}

/// The connection is opened with `SQLITE_OPEN_FULLMUTEX`, so SQLite serializes
/// access when planning workers perform concurrent point reads. Callers still
/// own the lifecycle and must not close the connection while work is active.
public final class OrganizerDatabase: @unchecked Sendable {
    private let url: URL
    private var database: OpaquePointer?

    public init(url: URL, readOnly: Bool = false, journalPolicy: OrganizerJournalPolicy = .automatic) throws {
        self.url = url

        var anchor: DestinationMetadataFile.Anchor?
        if !readOnly {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            // The cache lives in a user-selected destination: never create
            // tables inside a file some link or hard link points at. The
            // anchor is opened without following links; once SQLite has
            // opened the path it must still name that same file.
            // (SQLITE_OPEN_NOFOLLOW is not used: it rejects a link in any
            // path component, including /var -> /private/var.)
            anchor = try DestinationMetadataFile.openAnchor(at: url)
        }

        let flags = readOnly
            ? SQLITE_OPEN_READONLY
            : SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX

        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else {
            let message = Self.errorMessage(from: handle)
            sqlite3_close(handle)
            throw OrganizerDatabaseError.openFailed(message)
        }

        do {
            try anchor?.confirmPathStillRefersToFile()
        } catch {
            sqlite3_close(handle)
            throw error
        }

        database = handle

        if !readOnly, Self.usesRollbackJournal(for: journalPolicy, databaseURL: url) {
            try applyRollbackDeleteJournal()
            try initializeSchema()
            try runPendingMigrations()
            return
        }

        if !readOnly {
            // Wait up to 30 s before returning SQLITE_BUSY, instead of failing
            // immediately when another connection holds a write lock.
            try execute("PRAGMA busy_timeout=30000;")
            try execute("PRAGMA journal_mode=WAL;")
            try execute("PRAGMA synchronous=FULL;")
            // The SQLite default is 1000 pages; making it explicit prevents
            // surprises if a future change to the open-time PRAGMA order
            // accidentally disables auto-checkpointing on long-running
            // organize scans where the WAL can otherwise grow large enough
            // to matter on small destination volumes.
            try execute("PRAGMA wal_autocheckpoint=1000;")
            try initializeSchema()
            try runPendingMigrations()
        }
    }

    private static func usesRollbackJournal(for policy: OrganizerJournalPolicy, databaseURL: URL) -> Bool {
        switch policy {
        case .writeAheadLog:
            return false
        case .rollbackDelete:
            return true
        case .automatic:
            return NASVolumeClassifier.live.classify(databaseURL.deletingLastPathComponent()).kind != .local
        }
    }

    /// Rollback journaling for network folders: never leaves `-wal`/`-shm`
    /// files, and a switch that SQLite does not confirm refuses the open.
    private func applyRollbackDeleteJournal() throws {
        try execute("PRAGMA busy_timeout=30000;")
        let journalMode: String
        do {
            journalMode = try scalarString(statement: "PRAGMA journal_mode=DELETE;")
        } catch {
            // SQLite reports SQLITE_BUSY, not a mode string, when another
            // connection still holds the WAL. Report the mode it is still in.
            let reported = (try? scalarString(statement: "PRAGMA journal_mode;")) ?? "unknown"
            close()
            throw OrganizerDatabaseError.journalModeUnavailable(reported)
        }
        guard journalMode.lowercased() == "delete" else {
            close()
            throw OrganizerDatabaseError.journalModeUnavailable(journalMode)
        }
        try execute("PRAGMA synchronous=FULL;")
        let synchronous = try scalarInt(statement: "PRAGMA synchronous;")
        guard synchronous == 2 else {
            close()
            throw OrganizerDatabaseError.journalModeUnavailable("synchronous=\(synchronous)")
        }
    }

    deinit {
        close()
    }

    public func close() {
        if let database {
            sqlite3_close(database)
            self.database = nil
        }
    }

    public func initializeSchema() throws {
        try execute(
            """
            CREATE TABLE IF NOT EXISTS FileCache (
                id INTEGER,
                path TEXT,
                hash TEXT,
                size INTEGER,
                mtime REAL,
                PRIMARY KEY (id, path)
            );
            """
        )

        try execute(
            """
            CREATE TABLE IF NOT EXISTS CopyJobs (
                src_path TEXT PRIMARY KEY,
                dst_path TEXT,
                hash TEXT,
                status TEXT,
                run_id TEXT,
                intended_dst_path TEXT,
                actual_dst_path TEXT,
                mutation_state TEXT
            );
            """
        )

        try execute(
            """
            CREATE INDEX IF NOT EXISTS idx_copyjobs_status ON CopyJobs(status);
            """
        )

        try execute(
            """
            CREATE TABLE IF NOT EXISTS ReviewOverrides (
                identity TEXT,
                source_path TEXT,
                capture_date REAL,
                event_name TEXT,
                updated_at REAL,
                date_conflict_accepted INTEGER,
                batch_id TEXT,
                bucket_tz_offset INTEGER,
                date_conflict_accepted_source TEXT,
                date_is_item_specific INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (identity, source_path)
            );
            """
        )

        try Self.createReviewOverrideBatchTables(in: self)

        try Self.createDedupeMutationIdentitiesTable(in: self)

        // Schema-version registry. Future structural changes register a
        // migration in `Self.migrations` keyed by the target version and
        // bump `currentSchemaVersion`; on next open the missing migrations
        // run inside a single transaction.
        try execute(
            """
            CREATE TABLE IF NOT EXISTS Meta (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            """
        )
    }

    // MARK: - Schema versioning

    /// Bump this when adding a new entry to `Self.migrations`. Existing
    /// databases will run every migration whose key is `> oldVersion &&
    /// <= currentSchemaVersion` on next open.
    public static let currentSchemaVersion: Int = 8

    /// Migrations keyed by *target* version. v1 introduces the Meta table
    /// itself; the bare `CREATE TABLE IF NOT EXISTS` calls in
    /// `initializeSchema` are already idempotent, so v1 is a marker
    /// migration (no data transformation). Future changes append entries.
    ///
    /// `nonisolated(unsafe)` is used because the closures are pure (they
    /// only mutate the `OrganizerDatabase` passed in) and the table itself
    /// is read-only. Database access is already serialized by the
    /// per-connection lock the SQLite handle holds.
    private nonisolated(unsafe) static let migrations: [Int: (OrganizerDatabase) throws -> Void] = [
        1: { _ in
            // Marker migration: present-day schema is v1. Older databases
            // had no Meta table; reaching this point means they have it
            // now (initializeSchema just created it) and are version-managed.
        },
        2: { database in
            try createDedupeMutationIdentitiesTable(in: database)
        },
        3: { database in
            for statement in [
                "ALTER TABLE CopyJobs ADD COLUMN run_id TEXT",
                "ALTER TABLE CopyJobs ADD COLUMN intended_dst_path TEXT",
                "ALTER TABLE CopyJobs ADD COLUMN actual_dst_path TEXT",
                "ALTER TABLE CopyJobs ADD COLUMN mutation_state TEXT",
            ] {
                do { try database.execute(statement) }
                catch let error as OrganizerDatabaseError where error.isDuplicateColumnName { continue }
            }
        },
        4: { database in
            do { try database.execute("ALTER TABLE ReviewOverrides ADD COLUMN date_conflict_accepted INTEGER") }
            catch let error as OrganizerDatabaseError where error.isDuplicateColumnName {}
        },
        5: { database in
            for statement in [
                "ALTER TABLE ReviewOverrides ADD COLUMN batch_id TEXT",
                "ALTER TABLE ReviewOverrides ADD COLUMN bucket_tz_offset INTEGER",
            ] {
                do { try database.execute(statement) }
                catch let error as OrganizerDatabaseError where error.isDuplicateColumnName { continue }
            }
            try createReviewOverrideBatchTables(in: database)
        },
        6: { database in
            do { try database.execute("ALTER TABLE ReviewOverrides ADD COLUMN date_conflict_accepted_source TEXT") }
            catch let error as OrganizerDatabaseError where error.isDuplicateColumnName {}
        },
        7: { database in
            do { try database.execute("ALTER TABLE ReviewOverrideBatchItems ADD COLUMN prior_conflict_accepted_source TEXT") }
            catch let error as OrganizerDatabaseError where error.isDuplicateColumnName {}
        },
        8: { database in
            for statement in [
                "ALTER TABLE ReviewOverrides ADD COLUMN date_is_item_specific INTEGER NOT NULL DEFAULT 0",
                "ALTER TABLE ReviewOverrideBatchItems ADD COLUMN prior_date_is_item_specific INTEGER NOT NULL DEFAULT 0",
            ] {
                do { try database.execute(statement) }
                catch let error as OrganizerDatabaseError where error.isDuplicateColumnName { continue }
            }
        },
    ]

    private static func createDedupeMutationIdentitiesTable(in database: OrganizerDatabase) throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS DedupeMutationIdentities (
                path TEXT PRIMARY KEY,
                size INTEGER NOT NULL,
                mtime REAL NOT NULL,
                identity TEXT NOT NULL
            );
            """
        )
    }

    /// Returns the current schema version recorded in `Meta`. Returns 0 if
    /// no row is present (legacy database, or a freshly created one before
    /// the first migration applies).
    public func schemaVersion() throws -> Int {
        let statement = try prepare("SELECT value FROM Meta WHERE key = 'schema_version'")
        defer { sqlite3_finalize(statement) }
        let step = sqlite3_step(statement)
        if step == SQLITE_DONE { return 0 }
        guard step == SQLITE_ROW else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }
        return Int(Self.sqliteString(statement, column: 0) ?? "0") ?? 0
    }

    /// Apply every migration whose key is greater than the recorded
    /// version, inside a single immediate transaction. Either all pending
    /// migrations land and the version row is bumped, or nothing changes
    /// and an `OrganizerDatabaseError` is thrown — there is no "half
    /// migrated" intermediate state for callers to handle.
    public func runPendingMigrations() throws {
        let current = try schemaVersion()
        let target = Self.currentSchemaVersion
        guard current < target else { return }

        try execute("BEGIN IMMEDIATE TRANSACTION;")
        do {
            for next in (current + 1)...target {
                if let migration = Self.migrations[next] {
                    try migration(self)
                }
            }
            try writeSchemaVersion(target)
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    private func writeSchemaVersion(_ version: Int) throws {
        let statement = try prepare(
            "INSERT INTO Meta(key, value) VALUES ('schema_version', ?)" +
            " ON CONFLICT(key) DO UPDATE SET value = excluded.value"
        )
        defer { sqlite3_finalize(statement) }
        let versionString = String(version)
        sqlite3_bind_text(statement, 1, versionString, -1, Self.sqliteTransient)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    /// Run a passive WAL checkpoint with truncation. Callers invoke this
    /// after a large batch of writes so the WAL file is bounded — important
    /// on small destination volumes where the WAL is otherwise only
    /// auto-checkpointed at the 1000-page threshold and on connection close.
    /// Errors are surfaced rather than swallowed so callers can decide
    /// whether to retry or proceed.
    public func checkpoint() throws {
        guard let database else { throw OrganizerDatabaseError.databaseClosed }
        let rc = sqlite3_wal_checkpoint_v2(database, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        guard rc == SQLITE_OK else {
            throw OrganizerDatabaseError.executionFailed(lastErrorMessage())
        }
    }

    public func journalMode() throws -> String {
        try scalarString(statement: "PRAGMA journal_mode;")
    }

    public func synchronousMode() throws -> Int32 {
        try scalarInt(statement: "PRAGMA synchronous;")
    }

    public func loadRawCacheRecords(namespace: CacheNamespace) throws -> [RawFileCacheRecord] {
        var rows: [RawFileCacheRecord] = []
        try enumerateRawCacheRecordBatches(namespace: namespace) { batch in
            rows.append(contentsOf: batch)
        }
        return rows
    }

    public func cacheRecordCount(namespace: CacheNamespace) throws -> Int {
        let statement = try prepare("SELECT COUNT(*) FROM FileCache WHERE id = ?")
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_int(statement, 1, Int32(namespace.rawValue))

        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }

        return Int(sqlite3_column_int64(statement, 0))
    }

    public func enumerateRawCacheRecordBatches(
        namespace: CacheNamespace,
        batchSize: Int = 512,
        _ body: ([RawFileCacheRecord]) throws -> Void
    ) throws {
        let statement = try prepare("SELECT id, path, hash, size, mtime FROM FileCache WHERE id = ? ORDER BY path")
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_int(statement, 1, Int32(namespace.rawValue))

        var batch: [RawFileCacheRecord] = []
        batch.reserveCapacity(max(1, batchSize))

        while true {
            let stepResult = sqlite3_step(statement)
            if stepResult == SQLITE_DONE {
                break
            }
            guard stepResult == SQLITE_ROW else {
                throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
            }

            guard
                let namespaceValue = CacheNamespace(rawValue: Int(sqlite3_column_int(statement, 0))),
                let path = Self.sqliteString(statement, column: 1),
                let hash = Self.sqliteString(statement, column: 2)
            else {
                throw OrganizerDatabaseError.invalidIdentity(Self.sqliteString(statement, column: 2) ?? "")
            }

            batch.append(
                RawFileCacheRecord(
                    namespace: namespaceValue,
                    path: path,
                    hash: hash,
                    size: sqlite3_column_int64(statement, 3),
                    modificationTime: sqlite3_column_double(statement, 4)
                )
            )

            if batch.count >= max(1, batchSize) {
                try body(batch)
                batch.removeAll(keepingCapacity: true)
            }
        }

        if !batch.isEmpty {
            try body(batch)
        }
    }

    public func loadCacheRecords(namespace: CacheNamespace) throws -> [FileCacheRecord] {
        try loadRawCacheRecords(namespace: namespace).map { row in
            guard let typedRecord = row.typedRecord else {
                throw OrganizerDatabaseError.invalidIdentity(row.hash)
            }
            return typedRecord
        }
    }

    public func loadDedupeMutationIdentityRecords() throws -> [DedupeMutationIdentityRecord] {
        let statement = try prepare(
            "SELECT path, size, mtime, identity FROM DedupeMutationIdentities"
        )
        defer { sqlite3_finalize(statement) }

        var records: [DedupeMutationIdentityRecord] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard
                    let path = Self.sqliteString(statement, column: 0),
                    let identityRaw = Self.sqliteString(statement, column: 3),
                    let identity = FileIdentity(rawValue: identityRaw)
                else {
                    continue
                }
                records.append(DedupeMutationIdentityRecord(
                    path: path,
                    size: sqlite3_column_int64(statement, 1),
                    modificationTime: sqlite3_column_double(statement, 2),
                    identity: identity
                ))
            case SQLITE_DONE:
                return records
            default:
                throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    public func saveDedupeMutationIdentityRecords(
        _ records: [DedupeMutationIdentityRecord]
    ) throws {
        guard !records.isEmpty else { return }
        let statement = try prepare(
            """
            INSERT INTO DedupeMutationIdentities(path, size, mtime, identity)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(path) DO UPDATE SET
                size = excluded.size,
                mtime = excluded.mtime,
                identity = excluded.identity
            """
        )
        defer { sqlite3_finalize(statement) }

        try execute("BEGIN IMMEDIATE TRANSACTION;")
        do {
            for record in records {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                sqlite3_bind_text(statement, 1, record.path, -1, Self.sqliteTransient)
                sqlite3_bind_int64(statement, 2, record.size)
                sqlite3_bind_double(statement, 3, record.modificationTime)
                sqlite3_bind_text(statement, 4, record.identity.rawValue, -1, Self.sqliteTransient)
                guard sqlite3_step(statement) == SQLITE_DONE else {
                    throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
                }
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    public func loadRawCacheRecord(namespace: CacheNamespace, path: String) throws -> RawFileCacheRecord? {
        let statement = try prepare("SELECT id, path, hash, size, mtime FROM FileCache WHERE id = ? AND path = ?")
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_int(statement, 1, Int32(namespace.rawValue))
        sqlite3_bind_text(statement, 2, path, -1, Self.sqliteTransient)

        let stepResult = sqlite3_step(statement)
        guard stepResult == SQLITE_ROW else {
            if stepResult == SQLITE_DONE {
                return nil
            }
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }

        guard
            let namespaceValue = CacheNamespace(rawValue: Int(sqlite3_column_int(statement, 0))),
            let hash = Self.sqliteString(statement, column: 2)
        else {
            throw OrganizerDatabaseError.invalidIdentity(Self.sqliteString(statement, column: 2) ?? "")
        }

        return RawFileCacheRecord(
            namespace: namespaceValue,
            path: path,
            hash: hash,
            size: sqlite3_column_int64(statement, 3),
            modificationTime: sqlite3_column_double(statement, 4)
        )
    }

    public func loadCacheRecord(namespace: CacheNamespace, path: String) throws -> FileCacheRecord? {
        try loadRawCacheRecord(namespace: namespace, path: path)?.typedRecord
    }

    public func saveRawCacheRecords(_ records: [RawFileCacheRecord]) throws {
        try saveRawCacheRecords(records[...])
    }

    public func saveRawCacheRecords<S: Sequence>(_ records: S) throws where S.Element == RawFileCacheRecord {
        let statement = try prepare(
            "REPLACE INTO FileCache (id, path, hash, size, mtime) VALUES (?, ?, ?, ?, ?)"
        )
        defer { sqlite3_finalize(statement) }

        var wroteAnyRecords = false

        do {
            for record in records {
                if !wroteAnyRecords {
                    try execute("BEGIN IMMEDIATE TRANSACTION;")
                    wroteAnyRecords = true
                }

                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                sqlite3_bind_int(statement, 1, Int32(record.namespace.rawValue))
                sqlite3_bind_text(statement, 2, record.path, -1, Self.sqliteTransient)
                sqlite3_bind_text(statement, 3, record.hash, -1, Self.sqliteTransient)
                sqlite3_bind_int64(statement, 4, record.size)
                sqlite3_bind_double(statement, 5, record.modificationTime)

                guard sqlite3_step(statement) == SQLITE_DONE else {
                    throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
                }
            }

            if wroteAnyRecords {
                try execute("COMMIT;")
            }
        } catch {
            if wroteAnyRecords {
                try? execute("ROLLBACK;")
            }
            throw error
        }
    }

    public func saveCacheRecords(_ records: [FileCacheRecord]) throws {
        try saveRawCacheRecords(records.map(RawFileCacheRecord.init(cacheRecord:)))
    }

    public func deleteCacheRecord(namespace: CacheNamespace, path: String) throws {
        let statement = try prepare("DELETE FROM FileCache WHERE id = ? AND path = ?")
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_int(statement, 1, Int32(namespace.rawValue))
        sqlite3_bind_text(statement, 2, path, -1, Self.sqliteTransient)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func clearCache(namespace: CacheNamespace? = nil) throws {
        if let namespace {
            let statement = try prepare("DELETE FROM FileCache WHERE id = ?")
            defer { sqlite3_finalize(statement) }

            sqlite3_bind_int(statement, 1, Int32(namespace.rawValue))

            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
            }
        } else {
            try execute("DELETE FROM FileCache")
        }
    }

    public func enqueueQueuedJobs(_ jobs: [QueuedCopyJob]) throws {
        try enqueueQueuedJobs(jobs[...])
    }

    public func enqueueQueuedJobs<S: Sequence>(_ jobs: S) throws where S.Element == QueuedCopyJob {
        let statement = try prepare(
            """
            INSERT INTO CopyJobs (
                src_path, dst_path, hash, status,
                run_id, intended_dst_path, actual_dst_path, mutation_state
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(src_path) DO UPDATE SET
                dst_path = excluded.dst_path,
                hash = excluded.hash,
                status = excluded.status,
                run_id = excluded.run_id,
                intended_dst_path = excluded.intended_dst_path,
                actual_dst_path = excluded.actual_dst_path,
                mutation_state = excluded.mutation_state
            """
        )
        defer { sqlite3_finalize(statement) }

        var wroteAnyJobs = false

        do {
            for job in jobs {
                if !wroteAnyJobs {
                    try execute("BEGIN IMMEDIATE TRANSACTION;")
                    wroteAnyJobs = true
                }

                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                sqlite3_bind_text(statement, 1, job.sourcePath, -1, Self.sqliteTransient)
                sqlite3_bind_text(statement, 2, job.destinationPath, -1, Self.sqliteTransient)
                sqlite3_bind_text(statement, 3, job.hash, -1, Self.sqliteTransient)
                sqlite3_bind_text(statement, 4, job.status.rawValue, -1, Self.sqliteTransient)
                if let runID = job.runID?.uuidString {
                    sqlite3_bind_text(statement, 5, runID, -1, Self.sqliteTransient)
                } else { sqlite3_bind_null(statement, 5) }
                if let intended = job.intendedDestinationPath {
                    sqlite3_bind_text(statement, 6, intended, -1, Self.sqliteTransient)
                } else { sqlite3_bind_null(statement, 6) }
                if let actual = job.actualDestinationPath {
                    sqlite3_bind_text(statement, 7, actual, -1, Self.sqliteTransient)
                } else { sqlite3_bind_null(statement, 7) }
                if let mutationState = job.mutationState?.rawValue {
                    sqlite3_bind_text(statement, 8, mutationState, -1, Self.sqliteTransient)
                } else { sqlite3_bind_null(statement, 8) }

                guard sqlite3_step(statement) == SQLITE_DONE else {
                    throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
                }
            }

            if wroteAnyJobs {
                try execute("COMMIT;")
            }
        } catch {
            if wroteAnyJobs {
                try? execute("ROLLBACK;")
            }
            throw error
        }
    }

    /// Enqueue planned transfers, stamping every row with `runID`.
    ///
    /// `runID` is required rather than defaulted. `QueuedCopyJob.runID` is
    /// optional and used to default to nil here, so every row enqueued by a
    /// transfer carried a NULL `run_id` — which meant crash recovery could not
    /// tell which run a queued job belonged to, and a trial reservation taken at
    /// the gate could not be matched to the rows that prove what the run
    /// actually did.
    public func enqueuePlannedTransfers<S: Sequence>(
        _ transfers: S,
        runID: UUID
    ) throws where S.Element == PlannedTransfer {
        try enqueueQueuedJobs(
            transfers.lazy.map { transfer in
                QueuedCopyJob(
                    sourcePath: transfer.sourcePath,
                    destinationPath: transfer.destinationPath,
                    hash: transfer.identity.rawValue,
                    status: .pending,
                    runID: runID
                )
            }
        )
    }

    public func enqueueJobs(_ jobs: [CopyJobRecord]) throws {
        try enqueueQueuedJobs(jobs.map(QueuedCopyJob.init(copyJob:)))
    }

    public func loadQueuedJobs(
        status: CopyJobStatus? = nil,
        orderByInsertion: Bool = false
    ) throws -> [QueuedCopyJob] {
        var rows: [QueuedCopyJob] = []
        try enumerateQueuedJobBatches(status: status, orderByInsertion: orderByInsertion) { batch in
            rows.append(contentsOf: batch)
        }
        return rows
    }

    public func enumerateQueuedJobBatches(
        status: CopyJobStatus? = nil,
        runID: UUID? = nil,
        orderByInsertion: Bool = false,
        batchSize: Int = 512,
        _ body: ([QueuedCopyJob]) throws -> Void
    ) throws {
        var clauses: [String] = []
        if status != nil { clauses.append("status = ?") }
        if runID != nil { clauses.append("run_id = ?") }
        let whereClause = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let orderClause = orderByInsertion ? " ORDER BY rowid" : " ORDER BY src_path"
        let sql = "SELECT src_path, dst_path, hash, status, run_id, intended_dst_path, actual_dst_path, mutation_state FROM CopyJobs\(whereClause)\(orderClause)"

        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }

        var bindIndex: Int32 = 1
        if let status {
            sqlite3_bind_text(statement, bindIndex, status.rawValue, -1, Self.sqliteTransient)
            bindIndex += 1
        }
        if let runID {
            sqlite3_bind_text(statement, bindIndex, runID.uuidString, -1, Self.sqliteTransient)
        }

        var batch: [QueuedCopyJob] = []
        batch.reserveCapacity(max(1, batchSize))

        while true {
            let stepResult = sqlite3_step(statement)
            if stepResult == SQLITE_DONE {
                break
            }
            guard stepResult == SQLITE_ROW else {
                throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
            }

            guard
                let sourcePath = Self.sqliteString(statement, column: 0),
                let destinationPath = Self.sqliteString(statement, column: 1),
                let hash = Self.sqliteString(statement, column: 2),
                let statusString = Self.sqliteString(statement, column: 3),
                let jobStatus = CopyJobStatus(rawValue: statusString)
            else {
                throw OrganizerDatabaseError.invalidIdentity(Self.sqliteString(statement, column: 2) ?? "")
            }

            batch.append(
                QueuedCopyJob(
                    sourcePath: sourcePath,
                    destinationPath: destinationPath,
                    hash: hash,
                    status: jobStatus,
                    runID: Self.sqliteString(statement, column: 4).flatMap(UUID.init(uuidString:)),
                    intendedDestinationPath: Self.sqliteString(statement, column: 5),
                    actualDestinationPath: Self.sqliteString(statement, column: 6),
                    mutationState: Self.sqliteString(statement, column: 7).flatMap(CopyMutationState.init(rawValue:))
                )
            )

            if batch.count >= max(1, batchSize) {
                try body(batch)
                batch.removeAll(keepingCapacity: true)
            }
        }

        if !batch.isEmpty {
            try body(batch)
        }
    }

    public func loadCopyJobs(status: CopyJobStatus? = nil) throws -> [CopyJobRecord] {
        try loadQueuedJobs(status: status).map { row in
            guard let typedRecord = row.typedRecord else {
                throw OrganizerDatabaseError.invalidIdentity(row.hash)
            }
            return typedRecord
        }
    }

    /// How many jobs for `runID` reached a state that proves the copy landed.
    ///
    /// Used by trial reconciliation to finalize a reservation left open by a
    /// crash, so the definition is deliberately strict: `COPIED` *and* a
    /// `FINALIZED` mutation state. A row that is merely `INTENDED` or
    /// `TEMP_WRITTEN` records that a copy was attempted, not that it completed,
    /// and counting it would charge a customer for a file that never arrived.
    public func completedJobCount(runID: UUID) throws -> Int {
        let statement = try prepare(
            """
            SELECT COUNT(*) FROM CopyJobs
            WHERE run_id = ? AND status = ? AND mutation_state = ?
            """
        )
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, runID.uuidString, -1, Self.sqliteTransient)
        sqlite3_bind_text(statement, 2, CopyJobStatus.copied.rawValue, -1, Self.sqliteTransient)
        sqlite3_bind_text(statement, 3, CopyMutationState.finalized.rawValue, -1, Self.sqliteTransient)

        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    /// How many of `runID`'s jobs are still pending, and so could still copy.
    ///
    /// A crashed run leaves its unfinished jobs `PENDING` on purpose, so the
    /// user can resume and finish them. Until that queue is empty the run is not
    /// over, and its trial reservation must stay open: finalizing early would
    /// settle the charge at the partial count, and the resumed files would then
    /// copy for free because `finalize` only ever acts on an open reservation.
    ///
    /// "Start Fresh" clears the queue, so an abandoned run does eventually
    /// become settleable rather than staying charged forever.
    public func resumableJobCount(runID: UUID) throws -> Int {
        let statement = try prepare(
            "SELECT COUNT(*) FROM CopyJobs WHERE run_id = ? AND status = ?"
        )
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, runID.uuidString, -1, Self.sqliteTransient)
        sqlite3_bind_text(statement, 2, CopyJobStatus.pending.rawValue, -1, Self.sqliteTransient)

        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    /// How many of `runID`'s jobs the executor has started to mutate (any
    /// recorded `mutation_state`). Zero proves nothing was written under the
    /// run, which is the only condition in which its reservation may be
    /// released after execution began (CF-49).
    public func mutationStartedJobCount(runID: UUID) throws -> Int {
        let statement = try prepare(
            "SELECT COUNT(*) FROM CopyJobs WHERE run_id = ? AND mutation_state IS NOT NULL"
        )
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, runID.uuidString, -1, Self.sqliteTransient)

        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    public func queuedJobCount(status: CopyJobStatus? = nil, runID: UUID? = nil) throws -> Int {
        var clauses: [String] = []
        if status != nil { clauses.append("status = ?") }
        if runID != nil { clauses.append("run_id = ?") }
        if clauses.isEmpty {
            return Int(try scalarInt(statement: "SELECT COUNT(*) FROM CopyJobs"))
        }

        let statement = try prepare("SELECT COUNT(*) FROM CopyJobs WHERE " + clauses.joined(separator: " AND "))
        defer { sqlite3_finalize(statement) }
        var bindIndex: Int32 = 1
        if let status {
            sqlite3_bind_text(statement, bindIndex, status.rawValue, -1, Self.sqliteTransient)
            bindIndex += 1
        }
        if let runID {
            sqlite3_bind_text(statement, bindIndex, runID.uuidString, -1, Self.sqliteTransient)
        }

        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }

        return Int(sqlite3_column_int64(statement, 0))
    }

    public func pendingJobCount() throws -> Int {
        try queuedJobCount(status: .pending)
    }

    public func loadReviewOverrides() throws -> [ReviewOverride] {
        let statement = try prepare(
            "SELECT identity, source_path, capture_date, event_name, updated_at, date_conflict_accepted, batch_id, bucket_tz_offset, date_conflict_accepted_source, date_is_item_specific FROM ReviewOverrides ORDER BY source_path"
        )
        defer { sqlite3_finalize(statement) }

        var overrides: [ReviewOverride] = []
        while true {
            let stepResult = sqlite3_step(statement)
            if stepResult == SQLITE_DONE {
                break
            }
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

            let captureDate: Date?
            if sqlite3_column_type(statement, 2) == SQLITE_NULL {
                captureDate = nil
            } else {
                captureDate = Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))
            }

            let eventName = Self.sqliteString(statement, column: 3)
            let updatedAt = sqlite3_column_type(statement, 4) == SQLITE_NULL
                ? Date(timeIntervalSince1970: 0)
                : Date(timeIntervalSince1970: sqlite3_column_double(statement, 4))

            overrides.append(
                ReviewOverride(
                    identity: identity,
                    sourcePath: sourcePath,
                    captureDate: captureDate,
                    dateIsItemSpecific: sqlite3_column_int(statement, 9) != 0,
                    eventName: eventName,
                    dateConflictAccepted: sqlite3_column_int(statement, 5) != 0,
                    dateConflictAcceptedSource: Self.sqliteString(statement, column: 8).flatMap(DateResolutionSource.init(rawValue:)),
                    updatedAt: updatedAt,
                    bucketTimeZoneOffsetSeconds: sqlite3_column_type(statement, 7) == SQLITE_NULL
                        ? nil
                        : Int(sqlite3_column_int64(statement, 7)),
                    batchID: Self.sqliteString(statement, column: 6).flatMap { UUID(uuidString: $0) }
                )
            )
        }

        return overrides
    }

    public func loadReviewOverride(identity: FileIdentity, sourcePath: String) throws -> ReviewOverride? {
        let statement = try prepare(
            "SELECT identity, source_path, capture_date, event_name, updated_at, date_conflict_accepted, batch_id, bucket_tz_offset, date_conflict_accepted_source, date_is_item_specific FROM ReviewOverrides WHERE identity = ? AND source_path = ?"
        )
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, identity.rawValue, -1, Self.sqliteTransient)
        sqlite3_bind_text(statement, 2, sourcePath, -1, Self.sqliteTransient)

        let stepResult = sqlite3_step(statement)
        guard stepResult == SQLITE_ROW else {
            if stepResult == SQLITE_DONE {
                return nil
            }
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }

        let captureDate: Date?
        if sqlite3_column_type(statement, 2) == SQLITE_NULL {
            captureDate = nil
        } else {
            captureDate = Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))
        }

        return ReviewOverride(
            identity: identity,
            sourcePath: sourcePath,
            captureDate: captureDate,
            dateIsItemSpecific: sqlite3_column_int(statement, 9) != 0,
            eventName: Self.sqliteString(statement, column: 3),
            dateConflictAccepted: sqlite3_column_int(statement, 5) != 0,
            dateConflictAcceptedSource: Self.sqliteString(statement, column: 8).flatMap(DateResolutionSource.init(rawValue:)),
            updatedAt: sqlite3_column_type(statement, 4) == SQLITE_NULL
                ? Date(timeIntervalSince1970: 0)
                : Date(timeIntervalSince1970: sqlite3_column_double(statement, 4)),
            bucketTimeZoneOffsetSeconds: sqlite3_column_type(statement, 7) == SQLITE_NULL
                ? nil
                : Int(sqlite3_column_int64(statement, 7)),
            batchID: Self.sqliteString(statement, column: 6).flatMap { UUID(uuidString: $0) }
        )
    }

    public func saveReviewOverride(_ override: ReviewOverride) throws {
        guard override.captureDate != nil || override.eventName != nil || override.dateConflictAccepted else {
            try deleteReviewOverride(identity: override.identity, sourcePath: override.sourcePath)
            return
        }

        let statement = try prepare(
            """
            REPLACE INTO ReviewOverrides
            (identity, source_path, capture_date, event_name, updated_at, date_conflict_accepted, batch_id, bucket_tz_offset, date_conflict_accepted_source, date_is_item_specific)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
        )
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, override.identity.rawValue, -1, Self.sqliteTransient)
        sqlite3_bind_text(statement, 2, override.sourcePath, -1, Self.sqliteTransient)
        if let captureDate = override.captureDate {
            sqlite3_bind_double(statement, 3, captureDate.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(statement, 3)
        }
        if let eventName = override.eventName {
            sqlite3_bind_text(statement, 4, eventName, -1, Self.sqliteTransient)
        } else {
            sqlite3_bind_null(statement, 4)
        }
        sqlite3_bind_double(statement, 5, override.updatedAt.timeIntervalSince1970)
        sqlite3_bind_int(statement, 6, override.dateConflictAccepted ? 1 : 0)
        if let batchID = override.batchID {
            sqlite3_bind_text(statement, 7, batchID.uuidString, -1, Self.sqliteTransient)
        } else {
            sqlite3_bind_null(statement, 7)
        }
        if let offset = override.bucketTimeZoneOffsetSeconds {
            sqlite3_bind_int64(statement, 8, Int64(offset))
        } else {
            sqlite3_bind_null(statement, 8)
        }
        if let source = override.dateConflictAcceptedSource {
            sqlite3_bind_text(statement, 9, source.rawValue, -1, Self.sqliteTransient)
        } else {
            sqlite3_bind_null(statement, 9)
        }

        sqlite3_bind_int(statement, 10, override.dateIsItemSpecific ? 1 : 0)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func deleteReviewOverride(identity: FileIdentity, sourcePath: String) throws {
        let statement = try prepare("DELETE FROM ReviewOverrides WHERE identity = ? AND source_path = ?")
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, identity.rawValue, -1, Self.sqliteTransient)
        sqlite3_bind_text(statement, 2, sourcePath, -1, Self.sqliteTransient)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    /// Deletes all rows from `CopyJobs` whose status is `.pending`.
    public func clearPendingJobs() throws {
        try execute("DELETE FROM CopyJobs WHERE status = '\(CopyJobStatus.pending.rawValue)'")
    }

    /// Removes only pending jobs belonging to `runID`, leaving any other run's
    /// queue intact (used when releasing an unexecuted trial reservation, CF-49).
    public func clearPendingJobs(runID: UUID) throws {
        let statement = try prepare(
            "DELETE FROM CopyJobs WHERE status = ? AND run_id = ?"
        )
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, CopyJobStatus.pending.rawValue, -1, Self.sqliteTransient)
        sqlite3_bind_text(statement, 2, runID.uuidString, -1, Self.sqliteTransient)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    /// Truncates the entire `CopyJobs` table.
    /// Call this before a "Start Fresh" transfer so that stale records left by
    /// a previous run (including entries from older backend implementations) do not
    /// block `enqueuePlannedTransfers`'s `INSERT OR IGNORE` logic.
    public func clearAllJobs() throws {
        try execute("DELETE FROM CopyJobs")
    }

    /// The run ID already stamped on the queued jobs with `status`, but only
    /// when EVERY one of them carries it and they all agree.
    ///
    /// A resumed transfer must continue the run it is resuming rather than mint
    /// a new identity: the reservation, the receipt, and the recovery rows are
    /// all keyed by that ID.
    ///
    /// Three queues must read as "no run to resume", and the caller then falls
    /// back to a fresh ID:
    ///
    ///   - Empty.
    ///   - Every row untagged — jobs enqueued before run IDs were threaded.
    ///   - **Mixed**: rows disagreeing, *or* some rows tagged and others not.
    ///
    /// That last case is why this counts untagged rows instead of filtering them
    /// out. A queue holding one legacy `NULL` row and one tagged row has exactly
    /// one distinct non-null ID, so ignoring nulls would report agreement. The
    /// resume would then run both jobs under that ID, `updateJobMutation` would
    /// stamp the legacy row with it, and the receipt would claim both jobs
    /// belong to a reservation that only ever covered one — misattributing the
    /// charge, and later the refund.
    public func queuedRunID(status: CopyJobStatus = .pending) throws -> UUID? {
        let statement = try prepare(
            """
            SELECT COUNT(*), COUNT(run_id), COUNT(DISTINCT run_id), MIN(run_id)
            FROM CopyJobs WHERE status = ?
            """
        )
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, status.rawValue, -1, Self.sqliteTransient)

        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }

        let total = sqlite3_column_int64(statement, 0)
        let tagged = sqlite3_column_int64(statement, 1)
        let distinctIDs = sqlite3_column_int64(statement, 2)

        // `COUNT(run_id)` counts only non-null values, so `tagged == total`
        // is the untagged-row check.
        guard total > 0, tagged == total, distinctIDs == 1 else { return nil }

        // A single distinct value means MIN is that value. An unparseable one
        // is treated as no run to resume rather than adopted.
        return Self.sqliteString(statement, column: 3).flatMap(UUID.init(uuidString:))
    }

    public func updateJobStatus(sourcePath: String, status: CopyJobStatus) throws {
        let statement = try prepare("UPDATE CopyJobs SET status = ? WHERE src_path = ?")
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, status.rawValue, -1, Self.sqliteTransient)
        sqlite3_bind_text(statement, 2, sourcePath, -1, Self.sqliteTransient)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func updateJobMutation(
        sourcePath: String,
        runID: UUID?,
        intendedDestinationPath: String?,
        actualDestinationPath: String?,
        mutationState: CopyMutationState
    ) throws {
        let statement = try prepare(
            """
            UPDATE CopyJobs SET
                run_id = ?,
                intended_dst_path = ?,
                actual_dst_path = ?,
                mutation_state = ?
            WHERE src_path = ?
            """
        )
        defer { sqlite3_finalize(statement) }
        if let runID { sqlite3_bind_text(statement, 1, runID.uuidString, -1, Self.sqliteTransient) }
        else { sqlite3_bind_null(statement, 1) }
        if let intendedDestinationPath { sqlite3_bind_text(statement, 2, intendedDestinationPath, -1, Self.sqliteTransient) }
        else { sqlite3_bind_null(statement, 2) }
        if let actualDestinationPath { sqlite3_bind_text(statement, 3, actualDestinationPath, -1, Self.sqliteTransient) }
        else { sqlite3_bind_null(statement, 3) }
        sqlite3_bind_text(statement, 4, mutationState.rawValue, -1, Self.sqliteTransient)
        sqlite3_bind_text(statement, 5, sourcePath, -1, Self.sqliteTransient)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func destinationIndexSnapshot(
        namingRules: PlannerNamingRules = .chronoframeDefault
    ) throws -> DestinationIndexSnapshot {
        DestinationIndexSnapshot.fromRawCacheRecords(
            try loadRawCacheRecords(namespace: .destination),
            namingRules: namingRules,
            destinationRoot: url.deletingLastPathComponent()
        )
    }

    private func scalarString(statement sql: String) throws -> String {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }

        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }

        return Self.sqliteString(statement, column: 0) ?? ""
    }

    private func scalarInt(statement sql: String) throws -> Int32 {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }

        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw OrganizerDatabaseError.stepFailed(lastErrorMessage())
        }

        return sqlite3_column_int(statement, 0)
    }

    func execute(_ sql: String) throws {
        guard let database else {
            throw OrganizerDatabaseError.databaseClosed
        }

        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw OrganizerDatabaseError.executionFailed(lastErrorMessage())
        }
    }

    func prepare(_ sql: String) throws -> OpaquePointer? {
        guard let database else {
            throw OrganizerDatabaseError.databaseClosed
        }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw OrganizerDatabaseError.prepareFailed(lastErrorMessage())
        }
        return statement
    }

    func lastErrorMessage() -> String {
        Self.errorMessage(from: database)
    }

    static func errorMessage(from database: OpaquePointer?) -> String {
        if let database, let message = sqlite3_errmsg(database) {
            return String(cString: message)
        }
        return "Unknown SQLite error"
    }

    static func sqliteString(_ statement: OpaquePointer?, column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, column) else {
            return nil
        }
        return String(cString: pointer)
    }

    static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}
