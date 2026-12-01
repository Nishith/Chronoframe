import Darwin
import Foundation
import SQLite3
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreMediaLookupIndexTests: XCTestCase {
    private var directory: URL!
    private let destinationA = "/Volumes/Archive/Photos"
    private let destinationB = "/Users/test/Organized"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MediaLookupIndex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Put back any permission a test removed before deleting what it made.
        chmodRecursively(directory, mode: 0o755)
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Helpers

    private var indexURL: URL { directory.appendingPathComponent("lookup/index.db") }

    private func makeIndex() throws -> MediaLookupIndex {
        try MediaLookupIndex(url: indexURL)
    }

    private func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + seconds)
    }

    private func item(
        _ name: String,
        folder: String = "/Users/test/Camera",
        role: RunItemRole = .media,
        owner: String? = nil,
        outcome: RunItemOutcome = .copiedVerified,
        destination: String? = "default",
        identity: String? = "hash-1",
        asset: String? = nil
    ) -> RunOutcomeItem {
        RunOutcomeItem(
            sourcePath: "\(folder)/\(name)",
            sourceName: name,
            role: role,
            ownerSourcePath: owner,
            identityRawValue: identity,
            outcome: outcome,
            destinationPath: destination == "default" ? "\(destinationA)/2024/01/\(name)" : destination,
            photosAssetIdentifier: asset
        )
    }

    private func record(
        runID: UUID = UUID(),
        scope: RunOutcomeScope = .full,
        sourceKind: RunOutcomeSourceKind = .folder,
        destination: String? = nil,
        finishedAt: Date? = nil,
        receipts: [String] = [".organize_logs/audit_receipt_20240101_120000_A.json"],
        items: [RunOutcomeItem]
    ) -> RunOutcomeRecord {
        RunOutcomeRecord(
            runID: runID,
            scope: scope,
            sourceKind: sourceKind,
            receiptRelativePaths: receipts,
            sourceRoot: "/Users/test/Camera",
            destinationRoot: destination ?? destinationA,
            startedAt: date(-60),
            finishedAt: finishedAt ?? date(0),
            runStatus: "finished",
            items: items,
            exclusions: RunDiscoveryExclusions()
        )
    }

    private func names(_ hits: [MediaLookupHit]) -> [String] { hits.map(\.sourceName) }

    private func hit(
        destinationPath: String?,
        destinationRoot: String? = nil
    ) -> MediaLookupHit {
        MediaLookupHit(
            destinationRoot: destinationRoot ?? directory.path,
            runID: UUID(),
            sourcePath: "/src/IMG_0001.JPG",
            sourceName: "IMG_0001.JPG",
            role: .media,
            ownerSourcePath: nil,
            identityRawValue: nil,
            outcome: .copiedVerified,
            destinationPath: destinationPath,
            runFinishedAt: date(0),
            receiptRelativePath: nil,
            sourceKind: .folder,
            photosAssetIdentifier: nil
        )
    }

    private func rawCount(_ sql: String) -> Int {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(indexURL.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return -1 }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return -1 }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return -1 }
        return Int(sqlite3_column_int64(statement, 0))
    }

    private func rawExecute(_ sql: String) {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(indexURL.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return }
        defer { sqlite3_close(handle) }
        sqlite3_exec(handle, sql, nil, nil, nil)
    }

    private func chmodRecursively(_ url: URL, mode: mode_t) {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) else { return }
        chmod(url.path, mode)
        for case let child as URL in enumerator { chmod(child.path, mode) }
    }

    // MARK: - Ingest

    func testIngestIsIdempotentPerRun() throws {
        let index = try makeIndex()
        let runID = UUID()
        let full = record(runID: runID, items: [item("IMG_0001.JPG"), item("IMG_0002.JPG")])

        try index.ingest(record: full, relativePath: ".organize_logs/run_outcome_a.json", fileSize: 120)
        try index.ingest(record: full, relativePath: ".organize_logs/run_outcome_a.json", fileSize: 120)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "img")).count, 2)
        XCTAssertEqual(rawCount("SELECT COUNT(*) FROM Mappings;"), 2)
        XCTAssertEqual(rawCount("SELECT COUNT(*) FROM IndexedRecords;"), 1)

        // A newer full record for the same run replaces every earlier row.
        let rewritten = record(runID: runID, items: [item("IMG_0002.JPG"), item("IMG_0003.JPG")])
        try index.ingest(record: rewritten, relativePath: ".organize_logs/run_outcome_a.json", fileSize: 150)
        let hits = try index.search(MediaLookupQuery(nameContains: "img"))
        XCTAssertEqual(Set(names(hits)), ["IMG_0002.JPG", "IMG_0003.JPG"])
        XCTAssertEqual(rawCount("SELECT COUNT(*) FROM IndexedRecords;"), 1)

        XCTAssertTrue(index.hasRecord(destinationRoot: destinationA, runID: runID))
        XCTAssertFalse(index.hasRecord(destinationRoot: destinationB, runID: runID))
        XCTAssertFalse(index.hasRecord(destinationRoot: destinationA, runID: UUID()))
        XCTAssertTrue(index.isIndexed(destinationRoot: destinationA, relativePath: ".organize_logs/run_outcome_a.json", fileSize: 150))
        XCTAssertFalse(index.isIndexed(destinationRoot: destinationA, relativePath: ".organize_logs/run_outcome_a.json", fileSize: 120), "A changed size means the file must be read again.")
        XCTAssertFalse(index.isIndexed(destinationRoot: destinationB, relativePath: ".organize_logs/run_outcome_a.json", fileSize: 150))
    }

    func testFreeBatchRecordReplacesRowsLikeFull() throws {
        let index = try makeIndex()
        let runID = UUID()
        try index.ingest(
            record: record(runID: runID, scope: .freeBatch, items: [item("A.JPG"), item("B.JPG", outcome: .waiting, destination: nil)]),
            relativePath: "r1.json", fileSize: 1
        )
        try index.ingest(record: record(runID: runID, scope: .freeBatch, items: [item("C.JPG")]), relativePath: "r1.json", fileSize: 2)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: ".jpg")).map(\.sourceName), ["C.JPG"])
    }

    func testResumedRecordUpsertsWithoutRemovingEarlierRows() throws {
        let index = try makeIndex()
        let runID = UUID()
        let first = record(runID: runID, items: [
            item("IMG_0001.JPG"),
            item("IMG_0002.JPG", outcome: .unresolved, destination: nil, identity: nil),
        ])
        try index.ingest(record: first, relativePath: "first.json", fileSize: 10)

        let resumed = record(
            runID: runID, scope: .resumed, finishedAt: date(500),
            receipts: [".organize_logs/audit_receipt_20240101_130000_A_2.json"],
            items: [item("IMG_0002.JPG"), item("IMG_0004.JPG")]
        )
        try index.ingest(record: resumed, relativePath: "first_resumed.json", fileSize: 11)
        try index.ingest(record: resumed, relativePath: "first_resumed.json", fileSize: 11)

        let hits = try index.search(MediaLookupQuery(nameContains: "img_000"))
        XCTAssertEqual(hits.count, 3)
        XCTAssertEqual(rawCount("SELECT COUNT(*) FROM IndexedRecords;"), 2)
        let second = try XCTUnwrap(hits.first { $0.sourceName == "IMG_0002.JPG" })
        XCTAssertEqual(second.outcome, .copiedVerified, "The continued copy's row replaces the unresolved one")
        XCTAssertEqual(second.runFinishedAt, date(500))
        XCTAssertEqual(second.receiptRelativePath, ".organize_logs/audit_receipt_20240101_130000_A_2.json")
        let untouched = try XCTUnwrap(hits.first { $0.sourceName == "IMG_0001.JPG" })
        XCTAssertEqual(untouched.runFinishedAt, date(0))
    }

    func testLegacyReceiptIngestsAsCopiedVerified() throws {
        let index = try makeIndex()
        let runID = UUID()
        let receipt = RevertReceipt(
            schemaVersion: 3,
            timestamp: "2024-01-01T12:00:00Z",
            status: "COMPLETED",
            totalJobs: 2,
            transfers: [
                RevertReceiptTransfer(source: "/Users/test/Camera/IMG_0100.HEIC", dest: "\(destinationA)/2024/IMG_0100.HEIC", hash: "h1"),
                RevertReceiptTransfer(source: "/Users/test/Camera/IMG_0100.xmp", dest: "\(destinationA)/2024/IMG_0100.xmp", hash: "h2"),
            ],
            runID: runID
        )
        let relative = ".organize_logs/audit_receipt_20240101_120000_X.json"
        try index.ingestLegacyReceipt(receipt, destinationRoot: destinationA, relativePath: relative, fileSize: 77, finishedAt: date(0))
        try index.ingestLegacyReceipt(receipt, destinationRoot: destinationA, relativePath: relative, fileSize: 77, finishedAt: date(0))

        let hits = try index.search(MediaLookupQuery(nameContains: "img_0100"))
        XCTAssertEqual(hits.count, 2)
        let photo = try XCTUnwrap(hits.first { $0.sourceName == "IMG_0100.HEIC" })
        XCTAssertEqual(photo.outcome, .copiedVerified)
        XCTAssertEqual(photo.role, .media)
        XCTAssertEqual(photo.identityRawValue, "h1")
        XCTAssertEqual(photo.destinationPath, "\(destinationA)/2024/IMG_0100.HEIC")
        XCTAssertEqual(photo.runID, runID)
        XCTAssertEqual(photo.receiptRelativePath, relative)
        XCTAssertEqual(photo.sourceKind, .folder)
        XCTAssertNil(photo.photosAssetIdentifier)
        XCTAssertEqual(photo.runFinishedAt, date(0))
        let sidecar = try XCTUnwrap(hits.first { $0.sourceName == "IMG_0100.xmp" })
        XCTAssertEqual(sidecar.role, .companion, "Role comes from the destination name")
        XCTAssertTrue(index.isIndexed(destinationRoot: destinationA, relativePath: relative, fileSize: 77))
        XCTAssertTrue(index.hasRecord(destinationRoot: destinationA, runID: runID))
    }

    func testLegacyReceiptWithoutRunIDGetsStableDerivedRunID() throws {
        let index = try makeIndex()
        let receipt = RevertReceipt(
            transfers: [RevertReceiptTransfer(source: "/s/OLD_1.JPG", dest: "\(destinationA)/OLD_1.JPG", hash: "h")]
        )
        let relative = ".organize_logs/audit_receipt_20190101_000000_OLD.json"
        try index.ingestLegacyReceipt(receipt, destinationRoot: destinationA, relativePath: relative, fileSize: 5, finishedAt: date(0))
        try index.ingestLegacyReceipt(receipt, destinationRoot: destinationA, relativePath: relative, fileSize: 5, finishedAt: date(0))
        let first = try index.search(MediaLookupQuery(nameContains: "old_1"))
        XCTAssertEqual(first.count, 1, "Re-ingesting must not add a second row")

        // A different receipt path gets a different derived ID; the same path in another destination too.
        try index.ingestLegacyReceipt(receipt, destinationRoot: destinationA, relativePath: ".organize_logs/audit_receipt_20190102_000000_OLD.json", fileSize: 5, finishedAt: date(0))
        try index.ingestLegacyReceipt(receipt, destinationRoot: destinationB, relativePath: relative, fileSize: 5, finishedAt: date(0))
        let all = try index.search(MediaLookupQuery(nameContains: "old_1"))
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(Set(all.map(\.runID)).count, 3)

        // The derived ID survives reopening the index, so a later ingest still matches.
        let reopened = try makeIndex()
        try reopened.ingestLegacyReceipt(receipt, destinationRoot: destinationA, relativePath: relative, fileSize: 5, finishedAt: date(0))
        XCTAssertEqual(try reopened.search(MediaLookupQuery(nameContains: "old_1")).count, 3)
        XCTAssertEqual(first.first?.runID, all.first { $0.destinationRoot == destinationA && $0.receiptRelativePath == relative }?.runID)
    }

    func testLegacyReceiptNeverOverwritesAnOutcomeRecordRow() throws {
        let index = try makeIndex()
        let runID = UUID()
        try index.ingest(
            record: record(runID: runID, items: [item("IMG_0001.JPG", outcome: .alreadyPresent, identity: "from-record")]),
            relativePath: "rec.json", fileSize: 1
        )
        let receipt = RevertReceipt(
            schemaVersion: 3,
            transfers: [RevertReceiptTransfer(source: "/Users/test/Camera/IMG_0001.JPG", dest: "\(destinationA)/x/IMG_0001.JPG", hash: "from-receipt")],
            runID: runID
        )
        try index.ingestLegacyReceipt(receipt, destinationRoot: destinationA, relativePath: "r.json", fileSize: 1, finishedAt: date(9))
        let hits = try index.search(MediaLookupQuery(nameContains: "img_0001"))
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.identityRawValue, "from-record")
        XCTAssertEqual(hits.first?.outcome, .alreadyPresent)
    }

    // MARK: - Search

    func testSearchByNameIsCaseInsensitiveSubstring() throws {
        let index = try makeIndex()
        try index.ingest(record: record(items: [item("IMG_0001.JPG"), item("Holiday-Beach.heic"), item("notes.TXT")]), relativePath: "r.json", fileSize: 1)

        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: "img_0001"))), ["IMG_0001.JPG"])
        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: "BEACH"))), ["Holiday-Beach.heic"])
        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: "ay-be"))), ["Holiday-Beach.heic"])
        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: "  txt  "))), ["notes.TXT"], "Surrounding spaces are not part of the name")
        XCTAssertTrue(try index.search(MediaLookupQuery(nameContains: "nothing-like-this")).isEmpty)
    }

    func testSearchEscapesLikeWildcards() throws {
        let index = try makeIndex()
        try index.ingest(record: record(items: [
            item("a_b.jpg"), item("axb.jpg"), item("100%.jpg"), item("100x.jpg"), item("back\\slash.jpg"), item("plain.jpg"),
        ]), relativePath: "r.json", fileSize: 1)

        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: "a_b"))), ["a_b.jpg"])
        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: "100%"))), ["100%.jpg"])
        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: "%"))), ["100%.jpg"])
        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: "_"))), ["a_b.jpg"])
        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: "k\\s"))), ["back\\slash.jpg"])

        // The same escaping protects the folder prefix.
        try index.ingest(record: record(items: [
            item("p1.jpg", folder: "/photos/100%"), item("p2.jpg", folder: "/photos/100x"),
            item("p3.jpg", folder: "/photos/a_b"), item("p4.jpg", folder: "/photos/axb"),
        ]), relativePath: "r2.json", fileSize: 1)
        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: "p", sourceFolderPrefix: "/photos/100%"))), ["p1.jpg"])
        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: "p", sourceFolderPrefix: "/photos/a_b"))), ["p3.jpg"])
    }

    func testSearchTreatsQuotesAndSQLTextAsPlainText() throws {
        let index = try makeIndex()
        try index.ingest(record: record(items: [item("it's.jpg"), item("other.jpg")]), relativePath: "r.json", fileSize: 1)
        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: "it's"))), ["it's.jpg"])
        XCTAssertTrue(try index.search(MediaLookupQuery(nameContains: "'; DROP TABLE Mappings; --")).isEmpty)
        XCTAssertEqual(rawCount("SELECT COUNT(*) FROM Mappings;"), 2)
        XCTAssertTrue(try index.search(MediaLookupQuery(nameContains: "x", destinationRoot: "' OR 1=1 --")).isEmpty)
    }

    func testEmptyNameMatchesNothing() throws {
        let index = try makeIndex()
        try index.ingest(record: record(items: [item("IMG_0001.JPG")]), relativePath: "r.json", fileSize: 1)
        XCTAssertTrue(try index.search(MediaLookupQuery()).isEmpty)
        XCTAssertTrue(try index.search(MediaLookupQuery(nameContains: "")).isEmpty)
        XCTAssertTrue(try index.search(MediaLookupQuery(nameContains: "   \n\t")).isEmpty)
    }

    func testSearchFindsCompanionByItsOwnName() throws {
        let index = try makeIndex()
        let owner = "/Users/test/Camera/IMG_0200.HEIC"
        try index.ingest(record: record(items: [
            item("IMG_0200.HEIC"),
            item("IMG_0200.xmp", role: .companion, owner: owner),
            item("IMG_0200-edited.HEIC", role: .editedVersion, owner: owner),
        ]), relativePath: "r.json", fileSize: 1)
        let hits = try index.search(MediaLookupQuery(nameContains: ".xmp"))
        XCTAssertEqual(names(hits), ["IMG_0200.xmp"])
        XCTAssertEqual(hits.first?.role, .companion)
        XCTAssertEqual(hits.first?.ownerSourcePath, owner)
        let edited = try index.search(MediaLookupQuery(nameContains: "-edited"))
        XCTAssertEqual(edited.first?.role, .editedVersion)
        XCTAssertEqual(edited.first?.ownerSourcePath, owner)
    }

    func testSearchFiltersByDestinationSourcePrefixDateAndOutcome() throws {
        let index = try makeIndex()
        try index.ingest(record: record(destination: destinationA, finishedAt: date(100), items: [
            item("a1.jpg", folder: "/Users/test/Camera"),
            item("a2.jpg", folder: "/Users/test/Camera/Trip", outcome: .alreadyPresent),
            item("a3.jpg", folder: "/Users/test/Other", outcome: .failed, destination: nil),
        ]), relativePath: "a.json", fileSize: 1)
        try index.ingest(record: record(destination: destinationB, finishedAt: date(900), items: [
            item("b1.jpg", folder: "/Users/test/Camera", destination: "\(destinationB)/b1.jpg"),
        ]), relativePath: "b.json", fileSize: 1)

        func found(_ query: MediaLookupQuery) throws -> Set<String> { Set(names(try index.search(query))) }

        XCTAssertEqual(try found(MediaLookupQuery(nameContains: ".jpg")), ["a1.jpg", "a2.jpg", "a3.jpg", "b1.jpg"])
        XCTAssertEqual(try found(MediaLookupQuery(nameContains: ".jpg", destinationRoot: destinationB)), ["b1.jpg"])
        XCTAssertEqual(try found(MediaLookupQuery(nameContains: ".jpg", destinationRoot: destinationA)), ["a1.jpg", "a2.jpg", "a3.jpg"])
        XCTAssertEqual(try found(MediaLookupQuery(nameContains: ".jpg", sourceFolderPrefix: "/Users/test/Camera")), ["a1.jpg", "a2.jpg", "b1.jpg"])
        XCTAssertEqual(try found(MediaLookupQuery(nameContains: ".jpg", sourceFolderPrefix: "/Users/test/Camera/Trip")), ["a2.jpg"])
        XCTAssertEqual(try found(MediaLookupQuery(nameContains: ".jpg", sourceFolderPrefix: "")), ["a1.jpg", "a2.jpg", "a3.jpg", "b1.jpg"], "An empty prefix is no filter")
        XCTAssertEqual(try found(MediaLookupQuery(nameContains: ".jpg", finishedAfter: date(500))), ["b1.jpg"])
        XCTAssertEqual(try found(MediaLookupQuery(nameContains: ".jpg", finishedBefore: date(500))), ["a1.jpg", "a2.jpg", "a3.jpg"])
        XCTAssertEqual(try found(MediaLookupQuery(nameContains: ".jpg", finishedAfter: date(50), finishedBefore: date(200))), ["a1.jpg", "a2.jpg", "a3.jpg"])
        XCTAssertEqual(try found(MediaLookupQuery(nameContains: ".jpg", finishedAfter: date(100), finishedBefore: date(100))), ["a1.jpg", "a2.jpg", "a3.jpg"], "Both bounds are inclusive")
        XCTAssertEqual(try found(MediaLookupQuery(nameContains: ".jpg", outcomes: [.alreadyPresent])), ["a2.jpg"])
        XCTAssertEqual(try found(MediaLookupQuery(nameContains: ".jpg", outcomes: [.failed, .alreadyPresent])), ["a2.jpg", "a3.jpg"])
        XCTAssertEqual(try found(MediaLookupQuery(nameContains: ".jpg", destinationRoot: destinationA, sourceFolderPrefix: "/Users/test/Camera", outcomes: [.copiedVerified])), ["a1.jpg"])
    }

    func testSearchOrderAndLimit() throws {
        let index = try makeIndex()
        try index.ingest(record: record(finishedAt: date(10), items: [item("beta.jpg"), item("Alpha.jpg")]), relativePath: "old.json", fileSize: 1)
        try index.ingest(record: record(finishedAt: date(20), items: [item("gamma.jpg"), item("alpha.jpg", folder: "/Users/test/Other")]), relativePath: "new.json", fileSize: 1)

        let all = try index.search(MediaLookupQuery(nameContains: ".jpg"))
        XCTAssertEqual(names(all), ["alpha.jpg", "gamma.jpg", "Alpha.jpg", "beta.jpg"], "Newest copy first, then name")
        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: ".jpg", limit: 3))), ["alpha.jpg", "gamma.jpg", "Alpha.jpg"])
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: ".jpg", limit: 0)).count, 0)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: ".jpg", limit: -4)).count, 0)
        XCTAssertEqual(MediaLookupQuery().limit, 500)

        // Many rows: the default limit holds.
        let many = (0..<520).map { item(String(format: "bulk_%04d.jpg", $0)) }
        try index.ingest(record: record(finishedAt: date(30), items: many), relativePath: "bulk.json", fileSize: 1)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "bulk_")).count, 500)
    }

    func testHitCarriesReceiptPathRoleAndAssetIdentifier() throws {
        let index = try makeIndex()
        let runID = UUID()
        let owner = "/staging/ABC/IMG_0300.HEIC"
        try index.ingest(record: record(
            runID: runID, sourceKind: .applePhotos, finishedAt: date(42),
            receipts: [".organize_logs/audit_receipt_20240101_120000_R.json"],
            items: [
                item("IMG_0300.HEIC", folder: "/staging/ABC", identity: "sha-1", asset: "ASSET-1/L0/001"),
                item("IMG_0300.xmp", folder: "/staging/ABC", role: .companion, owner: owner, identity: nil, asset: nil),
            ]
        ), relativePath: "r.json", fileSize: 1)

        let photo = try XCTUnwrap(try index.search(MediaLookupQuery(nameContains: "0300.heic")).first)
        XCTAssertEqual(photo.destinationRoot, destinationA)
        XCTAssertEqual(photo.runID, runID)
        XCTAssertEqual(photo.sourcePath, "/staging/ABC/IMG_0300.HEIC")
        XCTAssertEqual(photo.sourceName, "IMG_0300.HEIC")
        XCTAssertEqual(photo.role, .media)
        XCTAssertNil(photo.ownerSourcePath)
        XCTAssertEqual(photo.identityRawValue, "sha-1")
        XCTAssertEqual(photo.outcome, .copiedVerified)
        XCTAssertEqual(photo.destinationPath, "\(destinationA)/2024/01/IMG_0300.HEIC")
        XCTAssertEqual(photo.runFinishedAt, date(42))
        XCTAssertEqual(photo.receiptRelativePath, ".organize_logs/audit_receipt_20240101_120000_R.json", "The copy's single receipt")
        XCTAssertEqual(photo.sourceKind, .applePhotos)
        XCTAssertEqual(photo.photosAssetIdentifier, "ASSET-1/L0/001")
        XCTAssertEqual(photo.id, "\(destinationA)|\(runID)|/staging/ABC/IMG_0300.HEIC")

        let sidecar = try XCTUnwrap(try index.search(MediaLookupQuery(nameContains: "0300.xmp")).first)
        XCTAssertEqual(sidecar.role, .companion)
        XCTAssertEqual(sidecar.ownerSourcePath, owner)
        XCTAssertNil(sidecar.identityRawValue)
        XCTAssertNil(sidecar.photosAssetIdentifier)
    }

    func testRecordJoiningSeveralReceiptsHasNoReceiptLink() throws {
        let index = try makeIndex()
        try index.ingest(record: record(
            receipts: [".organize_logs/audit_receipt_20240101_120000_R.json", ".organize_logs/audit_receipt_20240101_120000_R_2.json"],
            items: [item("IMG_0600.JPG"), item("IMG_0601.JPG", outcome: .alreadyPresent)]
        ), relativePath: "r.json", fileSize: 1)
        let hits = try index.search(MediaLookupQuery(nameContains: "img_060"))
        XCTAssertEqual(hits.count, 2)
        XCTAssertTrue(hits.allSatisfy { $0.receiptRelativePath == nil }, "No receipt can be named as the one that lists the file")
    }

    func testRecordWithoutReceiptsHasNoReceiptPath() throws {
        let index = try makeIndex()
        try index.ingest(record: record(receipts: [], items: [item("IMG_0400.JPG", outcome: .alreadyPresent)]), relativePath: "r.json", fileSize: 1)
        XCTAssertNil(try index.search(MediaLookupQuery(nameContains: "0400")).first?.receiptRelativePath)
    }

    func testSearchSkipsRowsItCannotInterpret() throws {
        let index = try makeIndex()
        try index.ingest(record: record(items: [item("good.jpg")]), relativePath: "r.json", fileSize: 1)
        let runID = UUID().uuidString
        rawExecute("""
        INSERT INTO Mappings (destination_root, run_id, source_path, source_name_lower, role, outcome, run_finished_at, source_kind)
        VALUES ('\(destinationA)', '\(runID)', '/s/future-outcome.jpg', 'future-outcome.jpg', 'media', 'someOutcomeFromTheFuture', 1, 'folder');
        INSERT INTO Mappings (destination_root, run_id, source_path, source_name_lower, role, outcome, run_finished_at, source_kind)
        VALUES ('\(destinationA)', '\(runID)', '/s/future-role.jpg', 'future-role.jpg', 'someRole', 'copiedVerified', 1, 'folder');
        INSERT INTO Mappings (destination_root, run_id, source_path, source_name_lower, role, outcome, run_finished_at, source_kind)
        VALUES ('\(destinationA)', '\(runID)', '/s/future-kind.jpg', 'future-kind.jpg', 'media', 'copiedVerified', 1, 'someKind');
        INSERT INTO Mappings (destination_root, run_id, source_path, source_name_lower, role, outcome, run_finished_at, source_kind)
        VALUES ('\(destinationA)', 'not-a-uuid', '/s/bad-run.jpg', 'bad-run.jpg', 'media', 'copiedVerified', 1, 'folder');
        """)
        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: ".jpg"))), ["good.jpg"], "Rows it cannot read are left out, never guessed")
    }

    func testForgetRemovesDestination() throws {
        let index = try makeIndex()
        try index.ingest(record: record(destination: destinationA, items: [item("a.jpg")]), relativePath: "a.json", fileSize: 1)
        try index.ingest(record: record(destination: destinationB, items: [item("b.jpg", destination: nil)]), relativePath: "b.json", fileSize: 1)

        try index.forget(destinationRoot: destinationA)
        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: ".jpg"))), ["b.jpg"])
        XCTAssertFalse(index.isIndexed(destinationRoot: destinationA, relativePath: "a.json", fileSize: 1))
        XCTAssertTrue(index.isIndexed(destinationRoot: destinationB, relativePath: "b.json", fileSize: 1))

        // It is a cache: the same record can be indexed again.
        try index.ingest(record: record(destination: destinationA, items: [item("a.jpg")]), relativePath: "a.json", fileSize: 1)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: ".jpg")).count, 2)
    }

    func testIndexSurvivesReopening() throws {
        let runID = UUID()
        do {
            let index = try makeIndex()
            try index.ingest(record: record(runID: runID, items: [item("IMG_0500.JPG")]), relativePath: "r.json", fileSize: 9)
        }
        let reopened = try makeIndex()
        XCTAssertEqual(names(try reopened.search(MediaLookupQuery(nameContains: "0500"))), ["IMG_0500.JPG"])
        XCTAssertTrue(reopened.isIndexed(destinationRoot: destinationA, relativePath: "r.json", fileSize: 9))
        XCTAssertTrue(reopened.hasRecord(destinationRoot: destinationA, runID: runID))
    }

    // MARK: - Errors

    func testErrorsCarryNoSQLiteText() throws {
        // A location that cannot hold a file: its parent is a regular file.
        let blocker = directory.appendingPathComponent("blocker")
        XCTAssertTrue(FileManager.default.createFile(atPath: blocker.path, contents: Data("x".utf8)))
        var errors: [Error] = []
        do { _ = try MediaLookupIndex(url: blocker.appendingPathComponent("index.db")) } catch { errors.append(error) }

        // A file that is not an index.
        let corrupt = directory.appendingPathComponent("corrupt.db")
        try Data("this is definitely not a database, just some text padded out to look big enough".utf8).write(to: corrupt)
        do { _ = try MediaLookupIndex(url: corrupt) } catch { errors.append(error) }

        // A location that is a directory.
        let folder = directory.appendingPathComponent("folder.db", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do { _ = try MediaLookupIndex(url: folder) } catch { errors.append(error) }

        XCTAssertEqual(errors.count, 3, "Every unusable location must throw")
        for error in errors {
            XCTAssertTrue(error is MediaLookupIndexError, "Got \(type(of: error))")
            let text = [error.localizedDescription, String(describing: error), "\(error)"].joined(separator: " ").lowercased()
            for forbidden in ["sqlite", "database", "malformed", "errno", "posix", "code=", "not a database", "unable to open", "nserror"] {
                XCTAssertFalse(text.contains(forbidden), "Error text leaked \"\(forbidden)\": \(text)")
            }
            XCTAssertFalse(text.contains(directory.path.lowercased()), "Error text leaked a path")
            XCTAssertTrue(text.contains("nothing") || text.contains("not affected") || text.contains("unchanged"), "Reassures the customer: \(text)")
        }
        if let first = errors.first as? MediaLookupIndexError {
            XCTAssertFalse(first.diagnostic.isEmpty, "The raw reason stays available for logs")
        }
    }

    func testErrorFromFailingStatementCarriesNoSQLiteText() throws {
        let index = try makeIndex()
        rawExecute("DROP TABLE Mappings;")
        do {
            _ = try index.search(MediaLookupQuery(nameContains: "x"))
            XCTFail("A missing table must throw")
        } catch let error as MediaLookupIndexError {
            XCTAssertFalse(error.localizedDescription.lowercased().contains("no such table"))
            XCTAssertFalse(error.localizedDescription.lowercased().contains("sqlite"))
            XCTAssertTrue(error.diagnostic.lowercased().contains("no such table"), "Kept for logs only")
        }
        XCTAssertThrowsError(try index.ingest(record: record(items: [item("a.jpg")]), relativePath: "r.json", fileSize: 1))
        XCTAssertThrowsError(try index.forget(destinationRoot: destinationA))
        XCTAssertFalse(index.hasRecord(destinationRoot: destinationA, runID: UUID()))
        XCTAssertFalse(index.isIndexed(destinationRoot: destinationA, relativePath: "r.json", fileSize: 1))
    }

    func testFailedIngestRollsBackCompletely() throws {
        let index = try makeIndex()
        let runID = UUID()
        try index.ingest(record: record(runID: runID, items: [item("keep.jpg")]), relativePath: "r.json", fileSize: 1)
        // Make the second insert inside the transaction fail.
        rawExecute("DROP TABLE IndexedRecords;")
        XCTAssertThrowsError(try index.ingest(record: record(runID: runID, items: [item("other.jpg")]), relativePath: "r.json", fileSize: 2))
        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: ".jpg"))), ["keep.jpg"], "The delete and inserts of a failed ingest are undone")
    }

    // MARK: - Presence

    // AGENTS-INVARIANT: 30
    func testPresenceMapsExistsMissingInaccessible() {
        struct Stub: FilesystemPresenceChecking {
            let answers: [String: FilesystemPresence]
            func presence(at path: String) -> FilesystemPresence { answers[path] ?? .missing }
        }
        let checker = Stub(answers: [
            directory.path: .exists,
            "/dest/here.jpg": .exists,
            "/dest/gone.jpg": .missing,
            "/Volumes/Offline/locked.jpg": .inaccessible,
        ])
        XCTAssertEqual(MediaLookupPresenceEvaluator.presence(of: hit(destinationPath: "/dest/here.jpg"), checker: checker), .present)
        XCTAssertEqual(MediaLookupPresenceEvaluator.presence(of: hit(destinationPath: "/dest/gone.jpg"), checker: checker), .missing)
        XCTAssertEqual(
            MediaLookupPresenceEvaluator.presence(of: hit(destinationPath: "/Volumes/Offline/locked.jpg"), checker: checker),
            .unavailable,
            "An unreachable path is never reported as missing"
        )
        XCTAssertEqual(MediaLookupPresenceEvaluator.presence(of: hit(destinationPath: nil), checker: checker), .notApplicable)
        XCTAssertEqual(MediaLookupPresenceEvaluator.presence(of: hit(destinationPath: ""), checker: checker), .notApplicable)
    }

    // AGENTS-INVARIANT: 30
    func testMissingUnderUnreachableDestinationRootIsUnavailable() {
        struct Stub: FilesystemPresenceChecking {
            let answers: [String: FilesystemPresence]
            func presence(at path: String) -> FilesystemPresence { answers[path] ?? .missing }
        }
        // The drive is not mounted: the file and its folder both read as missing.
        let checker = Stub(answers: [:])
        XCTAssertEqual(
            MediaLookupPresenceEvaluator.presence(
                of: hit(destinationPath: "/Volumes/Offline/Library/a.jpg", destinationRoot: "/Volumes/Offline/Library"),
                checker: checker
            ),
            .unavailable,
            "A file under an unreachable destination is never reported as missing"
        )
        let inaccessibleRoot = Stub(answers: ["/Volumes/Offline/Library": .inaccessible])
        XCTAssertEqual(
            MediaLookupPresenceEvaluator.presence(
                of: hit(destinationPath: "/Volumes/Offline/Library/a.jpg", destinationRoot: "/Volumes/Offline/Library"),
                checker: inaccessibleRoot
            ),
            .unavailable
        )
    }

    func testMissingUnderReachableRootIsMissing() {
        struct Stub: FilesystemPresenceChecking {
            let answers: [String: FilesystemPresence]
            func presence(at path: String) -> FilesystemPresence { answers[path] ?? .missing }
        }
        let checker = Stub(answers: ["/dest/Library": .exists])
        XCTAssertEqual(
            MediaLookupPresenceEvaluator.presence(
                of: hit(destinationPath: "/dest/Library/gone.jpg", destinationRoot: "/dest/Library"),
                checker: checker
            ),
            .missing
        )
    }

    func testPresenceDoesNotFollowSymlinks() throws {
        let target = directory.appendingPathComponent("target.jpg")
        try Data("x".utf8).write(to: target)
        let link = directory.appendingPathComponent("link.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        XCTAssertEqual(MediaLookupPresenceEvaluator.presence(of: hit(destinationPath: link.path)), .present)

        // The target goes away: the link itself is still there and is not followed to find out.
        try FileManager.default.removeItem(at: target)
        XCTAssertEqual(MediaLookupPresenceEvaluator.presence(of: hit(destinationPath: link.path)), .present)
        XCTAssertEqual(MediaLookupPresenceEvaluator.presence(of: hit(destinationPath: target.path)), .missing)
        // Checking never removed the link.
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))
    }

    func testPresenceOfRealFilesUsesTheDefaultChecker() throws {
        let file = directory.appendingPathComponent("real.jpg")
        try Data("x".utf8).write(to: file)
        XCTAssertEqual(MediaLookupPresenceEvaluator.presence(of: hit(destinationPath: file.path)), .present)
        XCTAssertEqual(MediaLookupPresenceEvaluator.presence(of: hit(destinationPath: directory.appendingPathComponent("nope.jpg").path)), .missing)

        let locked = directory.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let inside = locked.appendingPathComponent("inside.jpg")
        try Data("x".utf8).write(to: inside)
        chmod(locked.path, 0)
        defer { chmod(locked.path, 0o755) }
        guard geteuid() != 0 else { return }
        XCTAssertEqual(MediaLookupPresenceEvaluator.presence(of: hit(destinationPath: inside.path)), .unavailable)
        chmod(locked.path, 0o755)
        XCTAssertTrue(FileManager.default.fileExists(atPath: inside.path), "Checking presence never deletes")
    }
}
