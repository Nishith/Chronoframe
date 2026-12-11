import CryptoKit
import Foundation
import SQLite3

// Cross-copy lookup (FAA C-05): type an original file name, get back where the
// file went, which copy put it there, and (by asking the filesystem) whether it
// is still there. The index is a cache derived from run outcome records and old
// receipts; deleting it loses nothing (D-FAA-02). It reads and writes only its
// own file under Application Support and never touches a library.

public struct MediaLookupQuery: Equatable, Sendable {
    /// Case-insensitive substring of the original file name. LIKE wildcards in
    /// the text are escaped. Empty or whitespace-only matches nothing.
    public var nameContains: String
    /// nil = every indexed destination.
    public var destinationRoot: String?
    public var sourceFolderPrefix: String?
    public var finishedAfter: Date?
    public var finishedBefore: Date?
    /// Empty = all outcomes.
    public var outcomes: Set<RunItemOutcome>
    public var limit: Int

    public init(
        nameContains: String = "",
        destinationRoot: String? = nil,
        sourceFolderPrefix: String? = nil,
        finishedAfter: Date? = nil,
        finishedBefore: Date? = nil,
        outcomes: Set<RunItemOutcome> = [],
        limit: Int = 500
    ) {
        self.nameContains = nameContains
        self.destinationRoot = destinationRoot
        self.sourceFolderPrefix = sourceFolderPrefix
        self.finishedAfter = finishedAfter
        self.finishedBefore = finishedBefore
        self.outcomes = outcomes
        self.limit = limit
    }
}

public struct MediaLookupHit: Equatable, Sendable, Identifiable {
    public var id: String { "\(destinationRoot)|\(runID)|\(sourcePath)" }
    public let destinationRoot: String
    public let runID: UUID
    public let sourcePath: String
    public let sourceName: String
    public let role: RunItemRole
    public let ownerSourcePath: String?
    public let identityRawValue: String?
    public let outcome: RunItemOutcome
    public let destinationPath: String?
    public let runFinishedAt: Date
    public let receiptRelativePath: String?
    public let sourceKind: RunOutcomeSourceKind
    public let photosAssetIdentifier: String?

    public init(
        destinationRoot: String,
        runID: UUID,
        sourcePath: String,
        sourceName: String,
        role: RunItemRole,
        ownerSourcePath: String?,
        identityRawValue: String?,
        outcome: RunItemOutcome,
        destinationPath: String?,
        runFinishedAt: Date,
        receiptRelativePath: String?,
        sourceKind: RunOutcomeSourceKind,
        photosAssetIdentifier: String?
    ) {
        self.destinationRoot = destinationRoot
        self.runID = runID
        self.sourcePath = sourcePath
        self.sourceName = sourceName
        self.role = role
        self.ownerSourcePath = ownerSourcePath
        self.identityRawValue = identityRawValue
        self.outcome = outcome
        self.destinationPath = destinationPath
        self.runFinishedAt = runFinishedAt
        self.receiptRelativePath = receiptRelativePath
        self.sourceKind = sourceKind
        self.photosAssetIdentifier = photosAssetIdentifier
    }
}

public enum MediaLookupPresence: Equatable, Sendable { case present, missing, unavailable, notApplicable }

/// Plain-language failure from the lookup index. `localizedDescription` and
/// `description` never carry SQLite text, error codes or paths; the raw reason
/// stays in `diagnostic` for logs only and must not be shown to a customer.
public enum MediaLookupIndexError: Error, LocalizedError, CustomStringConvertible, Equatable, Sendable {
    case storeFailed(diagnostic: String)

    public var diagnostic: String {
        switch self {
        case let .storeFailed(diagnostic): return diagnostic
        }
    }

    public var errorDescription: String? {
        "Chronoframe couldn't use its list of copied files on this Mac. Your photos, copies and receipts are not affected."
    }

    public var description: String { errorDescription ?? "" }
}

public final class MediaLookupIndex: @unchecked Sendable {
    private var database: OpaquePointer?
    private let lock = NSLock()
    /// The SQLite result code of the last `execute` or `prepare` that failed.
    private var lastErrorCode: Int32 = SQLITE_OK

    /// Opens the index at `url`. The index is only a cache (D-FAA-02), so a file
    /// SQLite cannot read as an index (corrupt, not a database, a schema this
    /// version cannot use) is moved aside under a timestamped name, together
    /// with its -wal and -shm files, and a fresh one is created. This is tried
    /// once; if the fresh index cannot be opened either, that error is thrown.
    /// Unsafe locations (a link, a directory) and busy or unwritable files are
    /// not recoverable this way and throw straight away.
    public init(url: URL) throws {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            throw MediaLookupIndexError.storeFailed(diagnostic: error.localizedDescription)
        }

        do {
            try openDatabase(at: url)
        } catch let failure as OpenFailure {
            guard failure.isRecoverable else { throw failure.error }
            do {
                try Self.moveAside(url)
            } catch {
                throw failure.error
            }
            do {
                try openDatabase(at: url)
            } catch let second as OpenFailure {
                throw second.error
            }
        }
    }

    /// An open that failed, and whether replacing the file could fix it.
    private struct OpenFailure: Error {
        let error: MediaLookupIndexError
        let isRecoverable: Bool
    }

    private func openDatabase(at url: URL) throws {
        // Same anchor sequence as NASAssessmentStore and OrganizerDatabase:
        // open without following links, then confirm SQLite opened that file.
        let anchor: DestinationMetadataFile.Anchor
        do {
            anchor = try DestinationMetadataFile.openAnchor(at: url)
        } catch {
            throw OpenFailure(error: .storeFailed(diagnostic: error.localizedDescription), isRecoverable: false)
        }

        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else {
            let message = Self.errorMessage(from: handle)
            let code = handle.map { sqlite3_errcode($0) } ?? SQLITE_CANTOPEN
            sqlite3_close(handle)
            throw OpenFailure(error: .storeFailed(diagnostic: message), isRecoverable: Self.isRecoverable(code))
        }

        do {
            try anchor.confirmPathStillRefersToFile()
        } catch {
            sqlite3_close(handle)
            throw OpenFailure(error: .storeFailed(diagnostic: error.localizedDescription), isRecoverable: false)
        }

        database = handle

        do {
            try execute("PRAGMA busy_timeout=30000;")
            // The index lives outside any library, so WAL is allowed.
            try execute("PRAGMA journal_mode=WAL;")
            try execute("PRAGMA synchronous=FULL;")
            try initializeSchema()
        } catch let error as MediaLookupIndexError {
            // `lastErrorCode`, not `sqlite3_errcode`: a rolled-back transaction has
            // already reset the connection's own code.
            let code = lastErrorCode
            close()
            throw OpenFailure(error: error, isRecoverable: Self.isRecoverable(code))
        }
    }

    /// Only a file SQLite reads as damaged or foreign, or a schema it cannot
    /// use, is worth replacing. Busy, read-only, permission and I/O failures
    /// say nothing about the file's contents.
    private static func isRecoverable(_ code: Int32) -> Bool {
        switch code & 0xFF {
        case SQLITE_CORRUPT, SQLITE_NOTADB, SQLITE_ERROR, SQLITE_MISMATCH: return true
        default: return false
        }
    }

    /// Renames the index and its -wal/-shm files to `<name>.unreadable-<timestamp>`.
    private static func moveAside(_ url: URL) throws {
        let stamp = String(Int64(Date().timeIntervalSince1970 * 1000))
        let manager = FileManager.default
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: url.path + suffix)
            guard manager.fileExists(atPath: source.path) else { continue }
            let target = URL(fileURLWithPath: url.path + ".unreadable-\(stamp)" + suffix)
            try manager.moveItem(at: source, to: target)
        }
    }

    deinit {
        close()
    }

    private func close() {
        lock.lock()
        defer { lock.unlock() }
        if let database {
            sqlite3_close(database)
            self.database = nil
        }
    }

    // MARK: - Ingest

    /// Idempotent. A `.full` or `.freeBatch` record replaces every row of
    /// (destination_root, run_id). A `.resumed` record upserts its rows and
    /// leaves the others.
    ///
    /// `destinationRoot` is the destination History is showing (D-FAA-214). When
    /// it differs from the root the record was written with (the destination was
    /// renamed or moved), rows and the indexed mark go under the given root, the
    /// record's root prefix on each destination path is replaced by it, and the
    /// rows and the indexed mark the run had under the old root are removed in
    /// the same transaction.
    public func ingest(
        record: RunOutcomeRecord,
        relativePath: String,
        fileSize: Int64,
        destinationRoot givenRoot: String? = nil
    ) throws {
        let recordRoot = record.destinationRoot
        let destinationRoot = givenRoot ?? recordRoot
        let isMoved = destinationRoot != recordRoot
        let runID = record.runID.uuidString
        // A record that joins several receipts cannot say which one lists a
        // file, so it links to none (fail closed).
        let receipt = record.receiptRelativePaths.count == 1 ? record.receiptRelativePaths.first : nil
        let rows: [[Value]] = record.items.map { item in
            let path = isMoved
                ? item.destinationPath.map { Self.replacingRoot(of: $0, from: recordRoot, to: destinationRoot) }
                : item.destinationPath
            return [
                .text(destinationRoot), .text(runID), .text(item.sourcePath),
                .text(Self.normalizedName(item.sourceName)), .text(item.role.rawValue), Self.optional(item.ownerSourcePath),
                Self.optional(item.identityRawValue), .text(item.outcome.rawValue), Self.optional(path),
                .double(record.finishedAt.timeIntervalSince1970), Self.optional(receipt), .text(record.sourceKind.rawValue),
                Self.optional(item.photosAssetIdentifier),
            ]
        }
        try locked {
            try inTransaction {
                if record.scope != .resumed {
                    try run(
                        "DELETE FROM Mappings WHERE destination_root = ? AND run_id = ?;",
                        [.text(destinationRoot), .text(runID)]
                    )
                }
                if isMoved {
                    try run(
                        "DELETE FROM Mappings WHERE destination_root = ? AND run_id = ?;",
                        [.text(recordRoot), .text(runID)]
                    )
                    // The old root has no rows now, so it must be read again the next
                    // time History shows it (a rename back, a duplicated library).
                    try run(
                        "DELETE FROM IndexedRecords WHERE destination_root = ? AND relative_path = ?;",
                        [.text(recordRoot), .text(relativePath)]
                    )
                }
                try runBatch(Self.insertSQL(verb: "INSERT OR REPLACE"), rows)
                try markIndexed(destinationRoot: destinationRoot, relativePath: relativePath, fileSize: fileSize)
            }
        }
    }

    /// A path equal to `oldRoot`, or under it at a "/" boundary, moves under
    /// `newRoot`; any other path is returned unchanged. Compared as exact UTF-8
    /// bytes: no case folding and no Unicode normalisation.
    private static func replacingRoot(of path: String, from oldRoot: String, to newRoot: String) -> String {
        if path.utf8.elementsEqual(oldRoot.utf8) { return newRoot }
        let prefix = oldRoot + "/"
        guard path.utf8.starts(with: prefix.utf8) else { return path }
        return newRoot + String(decoding: path.utf8.dropFirst(oldRoot.utf8.count), as: UTF8.self)
    }

    /// Receipts older than outcome records: every transfer becomes
    /// `copiedVerified` with the receipt hash as identity (D-FAA-10). Rows
    /// already present for the same run are never overwritten, so an outcome
    /// record's richer row always wins over its own receipt.
    public func ingestLegacyReceipt(
        _ receipt: RevertReceipt,
        destinationRoot: String,
        relativePath: String,
        fileSize: Int64,
        finishedAt: Date
    ) throws {
        let runID = (receipt.reservationRunID ?? receipt.runID
            ?? Self.derivedRunID(destinationRoot: destinationRoot, relativePath: relativePath)).uuidString
        let rows: [[Value]] = receipt.transfers.map { transfer in
            let name = URL(fileURLWithPath: transfer.source).lastPathComponent
            return [
                .text(destinationRoot), .text(runID), .text(transfer.source),
                .text(Self.normalizedName(name)),
                .text((MediaLibraryRules.isCopiedCompanionFile(path: transfer.dest) ? RunItemRole.companion : .media).rawValue),
                .null,
                .text(transfer.hash), .text(RunItemOutcome.copiedVerified.rawValue), .text(transfer.dest),
                .double(finishedAt.timeIntervalSince1970), .text(relativePath), .text(RunOutcomeSourceKind.folder.rawValue),
                .null,
            ]
        }
        try locked {
            try inTransaction {
                // The same receipt already indexed under another root (the destination
                // was renamed) is moved here, not listed twice (D-FAA-234). Only roots
                // that marked this receipt as a legacy one are touched, so rows that
                // came from an outcome record elsewhere are never removed.
                let oldRoots = try query(
                    """
                    SELECT DISTINCT destination_root FROM Mappings
                    WHERE destination_root IN (
                        SELECT destination_root FROM IndexedRecords
                        WHERE relative_path = ? AND destination_root <> ?)
                      AND run_id = ? AND receipt_relative_path = ?;
                    """,
                    [.text(relativePath), .text(destinationRoot), .text(runID), .text(relativePath)]
                ) { Self.text($0, 0) }.compactMap { $0 }
                for oldRoot in oldRoots {
                    try run(
                        "DELETE FROM Mappings WHERE destination_root = ? AND run_id = ? AND receipt_relative_path = ?;",
                        [.text(oldRoot), .text(runID), .text(relativePath)]
                    )
                    try run(
                        "DELETE FROM IndexedRecords WHERE destination_root = ? AND relative_path = ?;",
                        [.text(oldRoot), .text(relativePath)]
                    )
                }
                try runBatch(Self.insertSQL(verb: "INSERT OR IGNORE"), rows)
                try markIndexed(destinationRoot: destinationRoot, relativePath: relativePath, fileSize: fileSize)
            }
        }
    }

    public func isIndexed(destinationRoot: String, relativePath: String, fileSize: Int64) -> Bool {
        let size = try? locked {
            try queryOne(
                "SELECT file_size FROM IndexedRecords WHERE destination_root = ? AND relative_path = ?;",
                [.text(destinationRoot), .text(relativePath)]
            ) { Self.int64($0, 0) }
        }
        return size == fileSize
    }

    /// True when the run has any rows for this destination, including rows
    /// that came from a legacy receipt rather than an outcome record.
    public func hasRecord(destinationRoot: String, runID: UUID) -> Bool {
        let found = try? locked {
            try queryOne(
                "SELECT 1 FROM Mappings WHERE destination_root = ? AND run_id = ? LIMIT 1;",
                [.text(destinationRoot), .text(runID.uuidString)]
            ) { Self.int64($0, 0) }
        }
        return found != nil
    }

    // MARK: - Search

    /// Newest copy first, then by name. Rows this version cannot interpret are
    /// left out rather than guessed.
    public func search(_ lookup: MediaLookupQuery) throws -> [MediaLookupHit] {
        let needle = Self.normalizedName(lookup.nameContains.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty, lookup.limit > 0 else { return [] }

        // Outcomes this version can read only: a row it would drop afterwards
        // (D-FAA-164) must not be the "newest" one that hides an older, readable row.
        let known = RunItemOutcome.allCases.map(\.rawValue).sorted()
        var conditions = [
            "source_name_lower LIKE ? ESCAPE '\\'",
            "outcome IN (\(Array(repeating: "?", count: known.count).joined(separator: ", ")))",
        ]
        var values: [Value] = [.text("%\(Self.escapeLike(needle))%")] + known.map { Value.text($0) }
        if let destinationRoot = lookup.destinationRoot {
            conditions.append("destination_root = ?")
            values.append(.text(destinationRoot))
        }
        if let prefix = lookup.sourceFolderPrefix, !prefix.isEmpty {
            // The folder itself or anything under it at a "/" boundary, compared
            // as exact text: "/Photos/2020" must not match "/Photos/2020-old" or
            // "/photos/2020". `substr` counts characters, so use the same unit.
            var folder = prefix
            while folder.count > 1, folder.hasSuffix("/") { folder.removeLast() }
            let underFolder = folder.hasSuffix("/") ? folder : folder + "/"
            conditions.append("(source_path = ? OR substr(source_path, 1, ?) = ?)")
            values.append(.text(folder))
            values.append(.int(Int64(underFolder.unicodeScalars.count)))
            values.append(.text(underFolder))
        }
        if let after = lookup.finishedAfter {
            conditions.append("run_finished_at >= ?")
            values.append(.double(after.timeIntervalSince1970))
        }
        if let before = lookup.finishedBefore {
            conditions.append("run_finished_at <= ?")
            values.append(.double(before.timeIntervalSince1970))
        }
        if !lookup.outcomes.isEmpty {
            let outcomes = lookup.outcomes.map(\.rawValue).sorted()
            conditions.append("outcome IN (\(Array(repeating: "?", count: outcomes.count).joined(separator: ", ")))")
            values.append(contentsOf: outcomes.map { Value.text($0) })
        }
        values.append(.text(RunItemOutcome.copiedVerified.rawValue))
        values.append(.text(RunItemOutcome.copiedVerified.rawValue))
        values.append(.text(RunItemOutcome.copiedVerified.rawValue))
        values.append(.int(Int64(lookup.limit)))

        // One "seen again" row per file (D-FAA-223, D-FAA-233). The filters pick the
        // candidate rows first. Every copiedVerified candidate stays; of the other
        // candidates only the newest per (destination_root, source_path) does, ties
        // going to the greatest run_id, and not even that one when a copiedVerified
        // candidate for the same file finished at the same time or later. All of it
        // happens before LIMIT, with window functions only: a correlated subquery
        // over the candidates is quadratic on a large index.
        let sql = """
        WITH candidates AS (
            SELECT destination_root, run_id, source_path, source_name_lower, role, owner_source_path, identity,
                   outcome, destination_path, run_finished_at, receipt_relative_path, source_kind, photos_asset_id
            FROM Mappings
            WHERE \(conditions.joined(separator: " AND "))
        ), ranked AS (
            SELECT *, ROW_NUMBER() OVER (
                PARTITION BY destination_root, source_path, (outcome = ?)
                ORDER BY run_finished_at DESC, run_id DESC
            ) AS recency,
            MAX(CASE WHEN outcome = ? THEN run_finished_at END) OVER (
                PARTITION BY destination_root, source_path
            ) AS last_copy
            FROM candidates
        )
        SELECT destination_root, run_id, source_path, role, owner_source_path, identity, outcome,
               destination_path, run_finished_at, receipt_relative_path, source_kind, photos_asset_id
        FROM ranked
        WHERE outcome = ?
           OR (recency = 1 AND (last_copy IS NULL OR last_copy < run_finished_at))
        ORDER BY run_finished_at DESC, source_name_lower ASC, source_path ASC, run_id ASC
        LIMIT ?;
        """
        return try locked {
            try query(sql, values) { statement in Self.hit(from: statement) }.compactMap { $0 }
        }
    }

    public func forget(destinationRoot: String) throws {
        try locked {
            try inTransaction {
                try run("DELETE FROM Mappings WHERE destination_root = ?;", [.text(destinationRoot)])
                try run("DELETE FROM IndexedRecords WHERE destination_root = ?;", [.text(destinationRoot)])
            }
        }
    }

    /// Forgets one record file that no longer exists (C-16): in one transaction,
    /// the rows of its run ID under `destinationRoot`, and every indexed mark
    /// under that root whose relative path carries the same run ID, so a
    /// surviving record of the same run is read again. A path with no run ID
    /// forgets only its own mark.
    public func forgetRecord(destinationRoot: String, relativePath: String) throws {
        try locked {
            try inTransaction {
                guard let runID = Self.runID(inRelativePath: relativePath) else {
                    try run(
                        "DELETE FROM IndexedRecords WHERE destination_root = ? AND relative_path = ?;",
                        [.text(destinationRoot), .text(relativePath)]
                    )
                    return
                }
                try run(
                    "DELETE FROM Mappings WHERE destination_root = ? AND run_id = ?;",
                    [.text(destinationRoot), .text(runID.uuidString)]
                )
                let marks = try query(
                    "SELECT relative_path FROM IndexedRecords WHERE destination_root = ?;",
                    [.text(destinationRoot)]
                ) { Self.text($0, 0) }.compactMap { $0 }
                for mark in marks where mark == relativePath || Self.runID(inRelativePath: mark) == runID {
                    try run(
                        "DELETE FROM IndexedRecords WHERE destination_root = ? AND relative_path = ?;",
                        [.text(destinationRoot), .text(mark)]
                    )
                }
            }
        }
    }

    /// Relative paths of every record file marked as indexed under the root.
    /// Empty when the index cannot be read.
    public func indexedRecordPaths(destinationRoot: String) -> [String] {
        let paths = try? locked {
            try query(
                "SELECT relative_path FROM IndexedRecords WHERE destination_root = ? ORDER BY relative_path;",
                [.text(destinationRoot)]
            ) { Self.text($0, 0) }.compactMap { $0 }
        }
        return paths ?? []
    }

    /// The run ID inside `…/run_outcome_<ts>_<UUID>[_resumed[_2]].json`. A UUID
    /// has no underscore, so splitting the file name on "_" isolates it.
    private static func runID(inRelativePath relativePath: String) -> UUID? {
        let name = relativePath.split(separator: "/").last.map(String.init) ?? relativePath
        let stem = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? name
        for part in stem.split(separator: "_") {
            if let id = UUID(uuidString: String(part)) { return id }
        }
        return nil
    }

    // MARK: - Internals

    private enum Value {
        case int(Int64)
        case double(Double)
        case text(String)
        case null
    }

    /// The form a name is stored and searched in: canonical composition, then
    /// lowercase. A name typed as "café" (one character) must find the file
    /// whose name the filesystem or a camera wrote as "cafe" plus a combining
    /// accent, so both sides go through this one function.
    static func normalizedName(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func optional(_ text: String?) -> Value {
        text.map { Value.text($0) } ?? .null
    }

    private static func insertSQL(verb: String) -> String {
        """
        \(verb) INTO Mappings (
            destination_root, run_id, source_path, source_name_lower, role, owner_source_path,
            identity, outcome, destination_path, run_finished_at, receipt_relative_path, source_kind, photos_asset_id)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
    }

    private func markIndexed(destinationRoot: String, relativePath: String, fileSize: Int64) throws {
        try run(
            "INSERT OR REPLACE INTO IndexedRecords (destination_root, relative_path, file_size) VALUES (?, ?, ?);",
            [.text(destinationRoot), .text(relativePath), .int(fileSize)]
        )
    }

    /// Backslash-escapes `\`, `%` and `_` so user text matches literally under `LIKE ... ESCAPE '\'`.
    private static func escapeLike(_ text: String) -> String {
        var escaped = ""
        for character in text {
            if character == "\\" || character == "%" || character == "_" {
                escaped.append("\\")
            }
            escaped.append(character)
        }
        return escaped
    }

    /// A stable run ID for a receipt that names none: SHA-256 of the destination
    /// and the receipt's relative path, laid out as a version 5 UUID. Re-ingesting
    /// the same receipt therefore lands on the same rows.
    private static func derivedRunID(destinationRoot: String, relativePath: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data("chronoframe.legacy-receipt|\(destinationRoot)|\(relativePath)".utf8)))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    private static func hit(from statement: OpaquePointer) -> MediaLookupHit? {
        guard let destinationRoot = text(statement, 0),
              let runID = text(statement, 1).flatMap(UUID.init(uuidString:)),
              let sourcePath = text(statement, 2),
              let role = text(statement, 3).flatMap(RunItemRole.init(rawValue:)),
              let outcome = text(statement, 6).flatMap(RunItemOutcome.init(rawValue:)),
              let sourceKind = text(statement, 10).flatMap(RunOutcomeSourceKind.init(rawValue:))
        else {
            return nil
        }
        return MediaLookupHit(
            destinationRoot: destinationRoot,
            runID: runID,
            sourcePath: sourcePath,
            sourceName: URL(fileURLWithPath: sourcePath).lastPathComponent,
            role: role,
            ownerSourcePath: text(statement, 4),
            identityRawValue: text(statement, 5),
            outcome: outcome,
            destinationPath: text(statement, 7),
            runFinishedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 8)),
            receiptRelativePath: text(statement, 9),
            sourceKind: sourceKind,
            photosAssetIdentifier: text(statement, 11)
        )
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard database != nil else {
            throw MediaLookupIndexError.storeFailed(diagnostic: "The lookup index is closed.")
        }
        return try body()
    }

    private func inTransaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try execute("COMMIT;")
            return result
        } catch {
            sqlite3_exec(database, "ROLLBACK;", nil, nil, nil)
            throw error
        }
    }

    private func initializeSchema() throws {
        let statements = [
            """
            CREATE TABLE IF NOT EXISTS Mappings (
                destination_root TEXT NOT NULL, run_id TEXT NOT NULL, source_path TEXT NOT NULL,
                source_name_lower TEXT NOT NULL, role TEXT NOT NULL, owner_source_path TEXT,
                identity TEXT, outcome TEXT NOT NULL, destination_path TEXT,
                run_finished_at REAL NOT NULL, receipt_relative_path TEXT, source_kind TEXT NOT NULL,
                photos_asset_id TEXT,
                PRIMARY KEY (destination_root, run_id, source_path));
            """,
            "CREATE INDEX IF NOT EXISTS idx_mappings_name ON Mappings(source_name_lower);",
            "CREATE INDEX IF NOT EXISTS idx_mappings_finished ON Mappings(run_finished_at);",
            "CREATE INDEX IF NOT EXISTS idx_mappings_asset ON Mappings(photos_asset_id);",
            "CREATE TABLE IF NOT EXISTS IndexedRecords (destination_root TEXT NOT NULL, relative_path TEXT NOT NULL, file_size INTEGER NOT NULL, PRIMARY KEY (destination_root, relative_path));",
        ]
        try inTransaction {
            // Version 2 stores names Unicode-normalised (canonical composition,
            // lowercase). Rows written by version 1 are not, so they are dropped
            // with their indexed marks: the index is a cache, and History reads
            // every record and receipt again the next time it loads.
            let version = try queryOne("PRAGMA user_version;", []) { Self.int64($0, 0) } ?? 0
            if version < Self.schemaVersion {
                try execute("DROP TABLE IF EXISTS Mappings;")
                try execute("DROP TABLE IF EXISTS IndexedRecords;")
            }
            for statement in statements {
                try execute(statement)
            }
            if version < Self.schemaVersion {
                try execute("PRAGMA user_version = \(Self.schemaVersion);")
            }
        }
    }

    private static let schemaVersion: Int64 = 2

    // MARK: SQLite plumbing

    private func execute(_ sql: String) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(database, sql, nil, nil, &errorPointer) == SQLITE_OK else {
            let message = errorPointer.map { String(cString: $0) } ?? Self.errorMessage(from: database)
            lastErrorCode = database.map { sqlite3_errcode($0) } ?? SQLITE_ERROR
            sqlite3_free(errorPointer)
            throw MediaLookupIndexError.storeFailed(diagnostic: message)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            let message = Self.errorMessage(from: database)
            lastErrorCode = database.map { sqlite3_errcode($0) } ?? SQLITE_ERROR
            sqlite3_finalize(statement)
            throw MediaLookupIndexError.storeFailed(diagnostic: message)
        }
        return statement
    }

    /// Every value reaches SQLite through a bound parameter, never through the SQL text.
    private func bind(_ values: [Value], to statement: OpaquePointer) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let status: Int32
            switch value {
            case let .int(number): status = sqlite3_bind_int64(statement, index, number)
            case let .double(number): status = sqlite3_bind_double(statement, index, number)
            case let .text(string): status = sqlite3_bind_text(statement, index, string, -1, transient)
            case .null: status = sqlite3_bind_null(statement, index)
            }
            guard status == SQLITE_OK else {
                throw MediaLookupIndexError.storeFailed(diagnostic: Self.errorMessage(from: database))
            }
        }
    }

    private func run(_ sql: String, _ values: [Value]) throws {
        try runBatch(sql, [values])
    }

    private func runBatch(_ sql: String, _ batch: [[Value]]) throws {
        guard !batch.isEmpty else { return }
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        for values in batch {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            try bind(values, to: statement)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw MediaLookupIndexError.storeFailed(diagnostic: Self.errorMessage(from: database))
            }
        }
    }

    private func query<T>(_ sql: String, _ values: [Value], row: (OpaquePointer) throws -> T) throws -> [T] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)
        var results: [T] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_ROW {
                results.append(try row(statement))
            } else if status == SQLITE_DONE {
                return results
            } else {
                throw MediaLookupIndexError.storeFailed(diagnostic: Self.errorMessage(from: database))
            }
        }
    }

    private func queryOne<T>(_ sql: String, _ values: [Value], row: (OpaquePointer) throws -> T) throws -> T? {
        try query(sql, values, row: row).first
    }

    private static func errorMessage(from handle: OpaquePointer?) -> String {
        guard let handle, let message = sqlite3_errmsg(handle) else { return "Unknown SQLite error." }
        return String(cString: message)
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: pointer)
    }

    private static func int64(_ statement: OpaquePointer, _ column: Int32) -> Int64 {
        sqlite3_column_int64(statement, column)
    }
}

public enum MediaLookupPresenceEvaluator {
    /// nil destinationPath → `.notApplicable`; exists → `.present`; missing → `.missing` only when
    /// the destination root itself exists, else `.unavailable` (D-FAA-184); inaccessible → `.unavailable`.
    /// Never deletes, never follows a link (INV-30, D-FAA-08).
    public static func presence(
        of hit: MediaLookupHit,
        checker: any FilesystemPresenceChecking = POSIXFilesystemPresenceChecker()
    ) -> MediaLookupPresence {
        guard let path = hit.destinationPath, !path.isEmpty else { return .notApplicable }
        switch checker.presence(at: path) {
        case .exists: return .present
        case .missing:
            // A path outside the hit's root (a receipt older than Copy Summary records
            // keeps the location it was written at after a rename) is never "gone":
            // Chronoframe cannot say where the file is now (D-FAA-235).
            let isInsideRoot = path.utf8.elementsEqual(hit.destinationRoot.utf8)
                || path.utf8.starts(with: (hit.destinationRoot + "/").utf8)
            guard isInsideRoot else { return .unavailable }
            // An unreachable destination makes every path under it read as missing.
            return checker.presence(at: hit.destinationRoot) == .exists ? .missing : .unavailable
        case .inaccessible: return .unavailable
        }
    }
}
