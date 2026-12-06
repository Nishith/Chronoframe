import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

@MainActor
final class MediaLookupStoreTests: XCTestCase {
    private var directory: URL!
    private var destination: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MediaLookupStore-\(UUID().uuidString)", isDirectory: true)
        destination = directory.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(
            at: destination.appendingPathComponent(".organize_logs", isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Helpers

    private var indexURL: URL { directory.appendingPathComponent("lookup/index.db") }

    private func makeIndex() throws -> MediaLookupIndex {
        try MediaLookupIndex(url: indexURL)
    }

    private func makeStore(
        index: MediaLookupIndex,
        checker: any FilesystemPresenceChecking = POSIXFilesystemPresenceChecker()
    ) -> MediaLookupStore {
        MediaLookupStore(index: { index }, presenceChecker: checker)
    }

    private func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + seconds)
    }

    private func item(_ name: String, destinationPath: String? = nil) -> RunOutcomeItem {
        RunOutcomeItem(
            sourcePath: "/Users/test/Camera/\(name)",
            sourceName: name,
            role: .media,
            ownerSourcePath: nil,
            identityRawValue: "hash-\(name)",
            outcome: .copiedVerified,
            destinationPath: destinationPath ?? destination.appendingPathComponent("2024/\(name)").path,
            photosAssetIdentifier: nil
        )
    }

    private func record(
        runID: UUID,
        scope: RunOutcomeScope = .full,
        finishedAt: TimeInterval = 0,
        items: [RunOutcomeItem]
    ) -> RunOutcomeRecord {
        RunOutcomeRecord(
            runID: runID,
            scope: scope,
            sourceKind: .folder,
            receiptRelativePaths: [],
            sourceRoot: "/Users/test/Camera",
            destinationRoot: destination.path,
            startedAt: date(finishedAt - 60),
            finishedAt: date(finishedAt),
            runStatus: "finished",
            items: items,
            exclusions: RunDiscoveryExclusions()
        )
    }

    private func stem(_ runID: UUID, suffix: String = "") -> String {
        "20240101_120000_\(runID.uuidString)\(suffix)"
    }

    /// Writes a real run_outcome file and returns its History entry.
    @discardableResult
    private func writeRecordEntry(_ record: RunOutcomeRecord, stem: String, createdAt: TimeInterval = 0) throws -> RunHistoryEntry {
        let url = try RunOutcomeRecordIO.write(record, destinationRoot: destination, stem: stem)
        return historyEntry(kind: .runOutcome, url: url, createdAt: createdAt)
    }

    /// Writes a real legacy audit receipt and returns its History entry.
    @discardableResult
    private func writeReceiptEntry(
        runID: UUID,
        suffix: String = "",
        transfers: [RevertReceiptTransfer],
        createdAt: TimeInterval = 0
    ) throws -> RunHistoryEntry {
        let receipt = RevertReceipt(schemaVersion: 3, status: "COMPLETED", transfers: transfers, runID: runID)
        let url = destination
            .appendingPathComponent(".organize_logs/audit_receipt_\(stem(runID, suffix: suffix)).json")
        try JSONEncoder().encode(receipt).write(to: url)
        return historyEntry(kind: .auditReceipt, url: url, createdAt: createdAt)
    }

    private func historyEntry(kind: RunHistoryEntryKind, url: URL, createdAt: TimeInterval) -> RunHistoryEntry {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? nil
        return RunHistoryEntry(
            kind: kind,
            title: kind.title,
            path: url.path,
            relativePath: ".organize_logs/\(url.lastPathComponent)",
            fileSizeBytes: size,
            createdAt: date(createdAt)
        )
    }

    private func transfer(_ name: String) -> RevertReceiptTransfer {
        RevertReceiptTransfer(
            source: "/Users/test/Camera/\(name)",
            dest: destination.appendingPathComponent("2024/\(name)").path,
            hash: "hash-\(name)"
        )
    }

    private func names(_ hits: [MediaLookupHit]) -> [String] { hits.map(\.sourceName) }

    // MARK: - Search

    func testSearchPopulatesHitsAndPresenceOffMain() async throws {
        let index = try makeIndex()
        let present = destination.appendingPathComponent("2024/IMG_0001.JPG")
        try FileManager.default.createDirectory(at: present.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: present)
        let runID = UUID()
        try index.ingest(
            record: record(runID: runID, items: [item("IMG_0001.JPG"), item("IMG_0002.JPG")]),
            relativePath: ".organize_logs/run_outcome_a.json",
            fileSize: 10
        )
        let checker = RecordingPresenceChecker()
        let store = makeStore(index: index, checker: checker)
        store.query.nameContains = "img_000"

        await store.search()

        XCTAssertEqual(names(store.hits), ["IMG_0001.JPG", "IMG_0002.JPG"])
        let byName = Dictionary(uniqueKeysWithValues: store.hits.map { ($0.sourceName, $0) })
        let first = try XCTUnwrap(byName["IMG_0001.JPG"])
        let second = try XCTUnwrap(byName["IMG_0002.JPG"])
        XCTAssertEqual(store.presence[first.id], .present)
        XCTAssertEqual(store.presence[second.id], .missing)
        XCTAssertFalse(store.isSearching)
        XCTAssertNil(store.statusMessage)
        XCTAssertEqual(checker.checkedPaths.filter { $0 != destination.path }.count, 2, "one presence check per hit, not counting destination-root probes")
        XCTAssertTrue(checker.callThreadWasMain.allSatisfy { !$0 }, "presence checks must not run on the main thread")
    }

    func testLastCompletedNameIsSetOnlyWhenASearchCompletes() async throws {
        let index = try makeIndex()
        try index.ingest(
            record: record(runID: UUID(), items: [item("IMG_0001.JPG")]),
            relativePath: ".organize_logs/run_outcome_a.json",
            fileSize: 10
        )
        let store = makeStore(index: index)
        XCTAssertNil(store.lastCompletedName)

        store.query.nameContains = "img_9999"
        XCTAssertNil(store.lastCompletedName, "typing alone completes nothing")
        await store.search()
        XCTAssertEqual(store.lastCompletedName, "img_9999")
        XCTAssertEqual(store.hits, [])

        store.query.nameContains = "img_0001"
        XCTAssertEqual(store.lastCompletedName, "img_9999", "until the new search completes, the old name stands")
        await store.search()
        XCTAssertEqual(store.lastCompletedName, "img_0001")

        let failing = MediaLookupStore(index: { throw MediaLookupIndexError.storeFailed(diagnostic: "x") })
        failing.query.nameContains = "img"
        await failing.search()
        XCTAssertNil(failing.lastCompletedName, "a failed search is not an answer of no match")
    }

    func testEmptyQueryClearsHits() async throws {
        let index = try makeIndex()
        try index.ingest(
            record: record(runID: UUID(), items: [item("IMG_0001.JPG")]),
            relativePath: ".organize_logs/run_outcome_a.json",
            fileSize: 10
        )
        let opens = OpenCounter()
        let store = MediaLookupStore(index: { opens.increment(); return index })
        store.query.nameContains = "img"
        await store.search()
        XCTAssertEqual(store.hits.count, 1)
        let opensAfterRealSearch = opens.count

        store.query.nameContains = "   \t"
        await store.search()

        XCTAssertEqual(store.hits, [])
        XCTAssertEqual(store.presence, [:])
        XCTAssertEqual(opens.count, opensAfterRealSearch, "a blank name must not touch the index")
        XCTAssertFalse(store.isSearching)
    }

    func testEmptyQueryNeverOpensTheIndex() async {
        let opens = OpenCounter()
        let store = MediaLookupStore(index: { opens.increment(); throw MediaLookupIndexError.storeFailed(diagnostic: "x") })

        await store.search()

        XCTAssertEqual(store.hits, [])
        XCTAssertNil(store.statusMessage)
        XCTAssertEqual(opens.count, 0)
    }

    /// C-15 (D-FAA-215): the store asks for one row more than the limit, so it
    /// can tell "exactly limit" from "cut off", and never publishes the extra row.
    func testSearchReportsTruncationOnlyWhenMoreRowsExist() async throws {
        let index = try makeIndex()
        try index.ingest(
            record: record(runID: UUID(), items: (1...4).map { item("IMG_000\($0).JPG") }),
            relativePath: ".organize_logs/run_outcome_a.json",
            fileSize: 10
        )
        let store = makeStore(index: index)
        store.query.nameContains = "img_"

        store.query.limit = 4
        await store.search()
        XCTAssertEqual(store.hits.count, 4)
        XCTAssertFalse(store.isTruncated, "exactly `limit` rows is not a cut-off")

        store.query.limit = 3
        await store.search()
        XCTAssertEqual(store.hits.count, 3, "the extra row is never published")
        XCTAssertTrue(store.isTruncated)
        XCTAssertEqual(store.query.limit, 3, "the published query keeps its own limit")

        store.query.limit = 5
        await store.search()
        XCTAssertEqual(store.hits.count, 4)
        XCTAssertFalse(store.isTruncated, "a later complete search clears the note")
    }

    func testTruncationClearsWithTheHits() async throws {
        let index = try makeIndex()
        try index.ingest(
            record: record(runID: UUID(), items: (1...3).map { item("IMG_000\($0).JPG") }),
            relativePath: ".organize_logs/run_outcome_a.json",
            fileSize: 10
        )
        let store = makeStore(index: index)
        store.query.limit = 2
        store.query.nameContains = "img_"
        await store.search()
        XCTAssertTrue(store.isTruncated)

        store.query.nameContains = "  "
        await store.search()

        XCTAssertEqual(store.hits, [])
        XCTAssertFalse(store.isTruncated)
    }

    func testStatusMessageIsPlainOnIndexFailure() async {
        let store = MediaLookupStore(index: {
            throw MediaLookupIndexError.storeFailed(diagnostic: "SQLite error 14: unable to open database file")
        })
        store.query.nameContains = "img"

        await store.search()

        let expected = CoreL10n.text("Chronoframe couldn't open its file-name index. Your library and receipts are not affected.")
        XCTAssertEqual(store.statusMessage, expected)
        XCTAssertEqual(store.hits, [])
        let message = store.statusMessage ?? ""
        XCTAssertFalse(message.contains("SQLite"))
        XCTAssertFalse(message.contains("14"))
        XCTAssertFalse(store.isSearching)

        // Ingest reports the same sentence.
        let ingestStore = MediaLookupStore(index: {
            throw MediaLookupIndexError.storeFailed(diagnostic: "SQLite error 14")
        })
        await ingestStore.ingest(from: [], destinationRoot: destination.path)
        XCTAssertEqual(ingestStore.statusMessage, expected)
    }

    func testNewerSearchSupersedesOlderOne() async throws {
        let index = try makeIndex()
        try index.ingest(
            record: record(runID: UUID(), items: [item("IMG_0001.JPG"), item("DSC_0001.JPG")]),
            relativePath: ".organize_logs/run_outcome_a.json",
            fileSize: 10
        )
        let gate = BlockingPresenceChecker(blockedSubstring: "IMG_0001")
        let store = makeStore(index: index, checker: gate)

        store.query.nameContains = "img"
        let older = Task { await store.search() }
        // Wait until the older search is inside its presence checks.
        await gate.waitUntilBlocked()
        let olderHitID = try XCTUnwrap(store.hits.first?.id)

        store.query.nameContains = "dsc"
        await store.search()
        XCTAssertEqual(names(store.hits), ["DSC_0001.JPG"])

        gate.release()
        await older.value

        XCTAssertEqual(names(store.hits), ["DSC_0001.JPG"], "a superseded search must not publish")
        XCTAssertNil(store.presence[olderHitID], "a superseded search must not publish presence either")
        XCTAssertFalse(store.isSearching)
    }

    // MARK: - Presence scope

    func testPresenceRunsInsideDestinationScope() async throws {
        let index = try makeIndex()
        let otherRoot = directory.appendingPathComponent("Other", isDirectory: true).path
        try index.ingest(
            record: record(runID: UUID(), finishedAt: 10, items: [item("IMG_0001.JPG")]),
            relativePath: ".organize_logs/run_outcome_a.json",
            fileSize: 10
        )
        var other = record(runID: UUID(), finishedAt: 5, items: [
            RunOutcomeItem(
                sourcePath: "/Users/test/Camera/IMG_0002.JPG", sourceName: "IMG_0002.JPG", role: .media,
                ownerSourcePath: nil, identityRawValue: nil, outcome: .copiedVerified,
                destinationPath: "\(otherRoot)/IMG_0002.JPG", photosAssetIdentifier: nil
            ),
        ])
        other = RunOutcomeRecord(
            runID: other.runID, scope: other.scope, sourceKind: other.sourceKind,
            receiptRelativePaths: [], sourceRoot: other.sourceRoot, destinationRoot: otherRoot,
            startedAt: other.startedAt, finishedAt: other.finishedAt, runStatus: other.runStatus,
            items: other.items, exclusions: other.exclusions
        )
        try index.ingest(record: other, relativePath: ".organize_logs/run_outcome_b.json", fileSize: 10)

        let probe = ScopeProbe()
        let checker = ScopeObservingChecker(probe: probe)
        let store = makeStore(index: index, checker: checker)
        var requestedRoots: [String] = []
        store.setDestinationScopeProvider { root in
            requestedRoots.append(root)
            return probe.open(root)
        }
        store.query.nameContains = "img"

        await store.search()

        XCTAssertEqual(Set(requestedRoots), [destination.path, otherRoot])
        XCTAssertEqual(requestedRoots.count, 2, "one scope per distinct destination")
        XCTAssertEqual(
            checker.observations.filter { $0.path != destination.path && $0.path != otherRoot }.count,
            2,
            "one presence check per hit, not counting destination-root probes"
        )
        for observation in checker.observations {
            XCTAssertTrue(observation.scopeWasOpenForOwnRoot, "\(observation.path) was checked outside its destination scope")
        }
        XCTAssertEqual(probe.openCount, 0, "every scope is closed afterwards")
    }

    func testNilScopeProceedsWithoutOne() async throws {
        let index = try makeIndex()
        try index.ingest(
            record: record(runID: UUID(), items: [item("IMG_0001.JPG")]),
            relativePath: ".organize_logs/run_outcome_a.json",
            fileSize: 10
        )
        let store = makeStore(index: index)
        store.setDestinationScopeProvider { _ in nil }
        store.query.nameContains = "img"

        await store.search()

        XCTAssertEqual(store.hits.count, 1)
        XCTAssertEqual(store.presence[store.hits[0].id], .missing)
    }

    func testRefreshPresenceUpdatesOneHit() async throws {
        let index = try makeIndex()
        let file = destination.appendingPathComponent("2024/IMG_0001.JPG")
        try index.ingest(
            record: record(runID: UUID(), items: [item("IMG_0001.JPG")]),
            relativePath: ".organize_logs/run_outcome_a.json",
            fileSize: 10
        )
        let store = makeStore(index: index)
        store.query.nameContains = "img"
        await store.search()
        let hit = try XCTUnwrap(store.hits.first)
        XCTAssertEqual(store.presence[hit.id], .missing)

        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        await store.refreshPresence(for: hit)

        XCTAssertEqual(store.presence[hit.id], .present)
    }

    // MARK: - Ingest

    func testIngestIndexesNewRecordsAndLegacyReceiptsOnce() async throws {
        let index = try makeIndex()
        let recordedRun = UUID()
        let legacyRun = UUID()
        let recordEntry = try writeRecordEntry(
            record(runID: recordedRun, finishedAt: 20, items: [item("IMG_0001.JPG")]),
            stem: stem(recordedRun),
            createdAt: 20
        )
        let legacyEntry = try writeReceiptEntry(runID: legacyRun, transfers: [transfer("OLD_0001.JPG")], createdAt: 10)
        let store = makeStore(index: index)

        await store.ingest(from: [legacyEntry, recordEntry], destinationRoot: destination.path)

        XCTAssertTrue(index.isIndexed(
            destinationRoot: destination.path, relativePath: recordEntry.relativePath, fileSize: recordEntry.fileSizeBytes ?? -1
        ))
        XCTAssertTrue(index.isIndexed(
            destinationRoot: destination.path, relativePath: legacyEntry.relativePath, fileSize: legacyEntry.fileSizeBytes ?? -1
        ))
        let recorded = try index.search(MediaLookupQuery(nameContains: "img_0001"))
        XCTAssertEqual(recorded.map(\.runID), [recordedRun])
        let legacy = try index.search(MediaLookupQuery(nameContains: "old_0001"))
        XCTAssertEqual(legacy.map(\.runID), [legacyRun])
        XCTAssertEqual(legacy.first?.outcome, .copiedVerified)
        XCTAssertEqual(legacy.first?.runFinishedAt, date(10), "finishedAt comes from the History entry")
        XCTAssertNil(store.statusMessage)

        // A second pass over the SAME entries (same sizes) must not read the files
        // again: replace both with different, valid content and the new names must
        // stay unknown.
        try RunOutcomeRecordIO.write(
            record(runID: recordedRun, finishedAt: 20, items: [item("IMG_0001.JPG"), item("NEW_FROM_RECORD.JPG")]),
            destinationRoot: destination,
            stem: stem(recordedRun)
        )
        let receiptRun = legacyRun
        let rewritten = RevertReceipt(
            schemaVersion: 3, status: "COMPLETED",
            transfers: [transfer("OLD_0001.JPG"), transfer("NEW_FROM_RECEIPT.JPG")], runID: receiptRun
        )
        try JSONEncoder().encode(rewritten).write(to: URL(fileURLWithPath: legacyEntry.path))
        await store.ingest(from: [legacyEntry, recordEntry], destinationRoot: destination.path)
        XCTAssertNil(store.statusMessage)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "new_from_record")).count, 0)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "new_from_receipt")).count, 0)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "img_0001")).count, 1)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "old_0001")).count, 1)
    }

    func testLegacyReceiptSkippedWhenRunHasARecord() async throws {
        let index = try makeIndex()
        let run = UUID()
        let recordEntry = try writeRecordEntry(
            record(runID: run, items: [item("IMG_0001.JPG")]),
            stem: stem(run)
        )
        // The receipt lists a file the record does not: it must NOT be indexed.
        let receiptEntry = try writeReceiptEntry(runID: run, transfers: [transfer("ONLY_IN_RECEIPT.JPG")])
        // A receipt for another run is still legacy.
        let otherRun = UUID()
        let otherReceipt = try writeReceiptEntry(runID: otherRun, transfers: [transfer("OTHER_0001.JPG")])
        let store = makeStore(index: index)

        await store.ingest(from: [receiptEntry, otherReceipt, recordEntry], destinationRoot: destination.path)

        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "only_in_receipt")).count, 0)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "img_0001")).count, 1)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "other_0001")).count, 1)
        XCTAssertFalse(index.isIndexed(
            destinationRoot: destination.path, relativePath: receiptEntry.relativePath, fileSize: receiptEntry.fileSizeBytes ?? -1
        ))
    }

    /// D-FAA-170: a stopped-and-continued copy has two receipts for one run ID.
    /// Gating each receipt on `index.hasRecord` would drop the second one.
    func testSecondLegacyReceiptOfTheSameRunIsIndexed() async throws {
        let index = try makeIndex()
        let run = UUID()
        let first = try writeReceiptEntry(runID: run, transfers: [transfer("PART_ONE.JPG")], createdAt: 1)
        let second = try writeReceiptEntry(runID: run, suffix: "_2", transfers: [transfer("PART_TWO.JPG")], createdAt: 2)
        let store = makeStore(index: index)

        await store.ingest(from: [second, first], destinationRoot: destination.path)

        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "part_one")).count, 1)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "part_two")).count, 1)
    }

    func testResumedRecordFileNameCountsAsAHeldRunID() async throws {
        let index = try makeIndex()
        let run = UUID()
        let resumed = try writeRecordEntry(
            record(runID: run, scope: .resumed, items: [item("IMG_0009.JPG")]),
            stem: stem(run)
        )
        XCTAssertTrue(resumed.relativePath.contains("_resumed"))
        let receipt = try writeReceiptEntry(runID: run, transfers: [transfer("IN_RECEIPT.JPG")])
        let store = makeStore(index: index)

        await store.ingest(from: [receipt, resumed], destinationRoot: destination.path)

        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "img_0009")).count, 1)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "in_receipt")).count, 0)
    }

    func testResumedSnapshotsReplayByFinishTimeNotFileName() async throws {
        let index = try makeIndex()
        let run = UUID()
        // `_resumed_10` sorts before `_resumed_2` lexically; its record is the newer one.
        let older = record(runID: run, scope: .resumed, finishedAt: 10, items: [item("SAME.JPG", destinationPath: destination.appendingPathComponent("old/SAME.JPG").path)])
        let newer = record(runID: run, scope: .resumed, finishedAt: 20, items: [item("SAME.JPG", destinationPath: destination.appendingPathComponent("new/SAME.JPG").path)])
        let olderEntry = try writeRecordEntry(older, stem: stem(run, suffix: "_resumed_2"), createdAt: 5)
        let newerEntry = try writeRecordEntry(newer, stem: stem(run, suffix: "_resumed_10"), createdAt: 5)
        let store = makeStore(index: index)

        await store.ingest(from: [olderEntry, newerEntry], destinationRoot: destination.path)

        let hits = try index.search(MediaLookupQuery(nameContains: "same"))
        XCTAssertEqual(hits.count, 1)
        XCTAssertTrue(hits.first?.destinationPath?.contains("/new/") == true)
    }

    func testIngestRefreshesAnActiveSearch() async throws {
        let index = try makeIndex()
        let store = makeStore(index: index)
        store.query.nameContains = "late_arrival"
        await store.search()
        XCTAssertTrue(store.hits.isEmpty)

        let entry = try writeRecordEntry(
            record(runID: UUID(), items: [item("LATE_ARRIVAL.JPG")]),
            stem: stem(UUID())
        )
        await store.ingest(from: [entry], destinationRoot: destination.path)

        XCTAssertEqual(store.hits.count, 1)
    }

    func testRecordsAreIngestedInCreatedAtOrder() async throws {
        let index = try makeIndex()
        let run = UUID()
        let older = record(runID: run, finishedAt: 10, items: [item("FROM_OLD.JPG")])
        let newer = record(runID: run, finishedAt: 20, items: [item("FROM_NEW.JPG")])
        let olderEntry = try writeRecordEntry(older, stem: stem(run, suffix: "_2"), createdAt: 10)
        let newerEntry = try writeRecordEntry(newer, stem: stem(run), createdAt: 20)
        let store = makeStore(index: index)

        // Newest listed first (History order); the older one must still go in first,
        // so the newer full record replaces the run's rows last.
        await store.ingest(from: [newerEntry, olderEntry], destinationRoot: destination.path)

        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "from_new")).count, 1)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "from_old")).count, 0)
    }

    func testPresenceIsCheckedForAtMost200Hits() async throws {
        let index = try makeIndex()
        let items = (0..<201).map { item(String(format: "IMG_%04d.JPG", $0)) }
        try index.ingest(
            record: record(runID: UUID(), items: items),
            relativePath: ".organize_logs/run_outcome_a.json",
            fileSize: 10
        )
        let checker = RecordingPresenceChecker()
        let store = makeStore(index: index, checker: checker)
        store.query.nameContains = "img_"

        await store.search()

        XCTAssertEqual(store.hits.count, 201)
        XCTAssertEqual(checker.checkedPaths.filter { $0 != destination.path }.count, 200)
        XCTAssertLessThanOrEqual(
            checker.checkedPaths.filter { $0 == destination.path }.count,
            200,
            "at most one root probe per missing hit"
        )
        XCTAssertEqual(store.presence.count, 200)
    }

    /// D-FAA-172: the run ID comes from the file name, so a record that cannot be
    /// decoded still stops its run's receipts from being indexed as legacy.
    func testUndecodableRecordStillSuppressesLegacyIngestOfItsRun() async throws {
        let index = try makeIndex()
        let run = UUID()
        let badURL = destination.appendingPathComponent(".organize_logs/run_outcome_\(stem(run)).json")
        try Data("not json at all".utf8).write(to: badURL)
        let badEntry = historyEntry(kind: .runOutcome, url: badURL, createdAt: 5)
        let receiptEntry = try writeReceiptEntry(runID: run, transfers: [transfer("IN_RECEIPT.JPG")])
        let store = makeStore(index: index)

        await store.ingest(from: [receiptEntry, badEntry], destinationRoot: destination.path)

        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "in_receipt")).count, 0)
        XCTAssertFalse(index.isIndexed(
            destinationRoot: destination.path, relativePath: receiptEntry.relativePath, fileSize: receiptEntry.fileSizeBytes ?? -1
        ))
        XCTAssertNil(store.statusMessage)
    }

    /// History passes the profile's raw string; the engine writes the standardized one.
    func testTrailingSlashRootDoesNotReingest() async throws {
        let index = try makeIndex()
        let run = UUID()
        let recordEntry = try writeRecordEntry(
            record(runID: run, items: [item("IMG_0001.JPG")]),
            stem: stem(run)
        )
        let store = makeStore(index: index)
        await store.ingest(from: [recordEntry], destinationRoot: destination.path)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "img_0001")).count, 1)

        try RunOutcomeRecordIO.write(
            record(runID: run, items: [item("IMG_0001.JPG"), item("SECOND_READ.JPG")]),
            destinationRoot: destination,
            stem: stem(run)
        )
        await store.ingest(from: [recordEntry], destinationRoot: destination.path + "/")

        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "second_read")).count, 0, "the file was read again")
        XCTAssertTrue(index.isIndexed(
            destinationRoot: destination.path, relativePath: recordEntry.relativePath, fileSize: recordEntry.fileSizeBytes ?? -1
        ))
    }

    func testRenamedDestinationShowsCurrentPaths() async throws {
        let index = try makeIndex()
        let run = UUID()
        // The record was written for the old name of the destination.
        let oldRoot = "/Volumes/OldName/Library"
        let written = RunOutcomeRecord(
            runID: run, scope: .full, sourceKind: .folder, receiptRelativePaths: [],
            sourceRoot: "/Users/test/Camera", destinationRoot: oldRoot,
            startedAt: date(-60), finishedAt: date(0), runStatus: "finished",
            items: [item("IMG_0001.JPG", destinationPath: "\(oldRoot)/2024/IMG_0001.JPG")],
            exclusions: RunDiscoveryExclusions()
        )
        let entry = try writeRecordEntry(written, stem: stem(run))
        let present = destination.appendingPathComponent("2024/IMG_0001.JPG")
        try FileManager.default.createDirectory(at: present.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: present)
        let store = makeStore(index: index)

        await store.ingest(from: [entry], destinationRoot: destination.path)
        store.query.nameContains = "img_0001"
        await store.search()

        let hit = try XCTUnwrap(store.hits.first)
        XCTAssertEqual(store.hits.count, 1)
        XCTAssertEqual(hit.destinationRoot, destination.path)
        XCTAssertEqual(hit.destinationPath, present.path)
        XCTAssertEqual(store.presence[hit.id], .present, "The row points at the file where it is now")
        XCTAssertFalse(index.hasRecord(destinationRoot: oldRoot, runID: run))
    }

    func testRenameBackRestoresRows() async throws {
        let index = try makeIndex()
        let run = UUID()
        let entry = try writeRecordEntry(record(runID: run, items: [item("IMG_0001.JPG")]), stem: stem(run))
        let store = makeStore(index: index)
        let renamed = "/Volumes/Renamed/Library"

        await store.ingest(from: [entry], destinationRoot: destination.path)
        await store.ingest(from: [entry], destinationRoot: renamed)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "img_0001", destinationRoot: renamed)).count, 1)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "img_0001", destinationRoot: destination.path)).count, 0)

        // The folder is renamed back and History shows it again.
        await store.ingest(from: [entry], destinationRoot: destination.path)
        let restored = try index.search(MediaLookupQuery(nameContains: "img_0001", destinationRoot: destination.path))
        XCTAssertEqual(restored.count, 1, "The rows are read again, not lost")
        XCTAssertEqual(restored.first?.destinationPath, destination.appendingPathComponent("2024/IMG_0001.JPG").path)
    }

    func testMismatchedRootRecordIsIndexedOnceUnderTheCurrentRoot() async throws {
        let index = try makeIndex()
        let run = UUID()
        // The record names the destination it was written for; the destination has since moved.
        var moved = record(runID: run, items: [item("IMG_0001.JPG")])
        moved = RunOutcomeRecord(
            runID: moved.runID, scope: moved.scope, sourceKind: moved.sourceKind,
            receiptRelativePaths: [], sourceRoot: moved.sourceRoot, destinationRoot: "/Volumes/OldName/Library",
            startedAt: moved.startedAt, finishedAt: moved.finishedAt, runStatus: moved.runStatus,
            items: moved.items, exclusions: moved.exclusions
        )
        let entry = try writeRecordEntry(moved, stem: stem(run))
        let store = makeStore(index: index)

        await store.ingest(from: [entry], destinationRoot: destination.path)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "img_0001")).count, 1)
        XCTAssertTrue(index.isIndexed(destinationRoot: destination.path, relativePath: entry.relativePath, fileSize: try XCTUnwrap(entry.fileSizeBytes)))

        var changed = moved
        changed = RunOutcomeRecord(
            runID: changed.runID, scope: changed.scope, sourceKind: changed.sourceKind,
            receiptRelativePaths: [], sourceRoot: changed.sourceRoot, destinationRoot: "/Volumes/OldName/Library",
            startedAt: changed.startedAt, finishedAt: changed.finishedAt, runStatus: changed.runStatus,
            items: [item("IMG_0001.JPG"), item("SECOND_READ.JPG")], exclusions: changed.exclusions
        )
        try RunOutcomeRecordIO.write(changed, destinationRoot: destination, stem: stem(run))
        // The listing still carries the size from before the rewrite, as History's does within one load.
        await store.ingest(from: [entry], destinationRoot: destination.path)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "second_read")).count, 0, "not read again in this session")

        // A new session (a new store) does not read it again either.
        let nextSession = makeStore(index: index)
        await nextSession.ingest(from: [entry], destinationRoot: destination.path)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "second_read")).count, 0, "nor by a new store")
    }

    // MARK: - Removed records (WP-11, C-16, D-FAA-256)

    func testRemovedRecordIsForgottenWhenLogsFolderIsReachable() async throws {
        let index = try makeIndex()
        let goneRun = UUID()
        let keptRun = UUID()
        let goneEntry = try writeRecordEntry(
            record(runID: goneRun, items: [item("GONE_0001.JPG")]), stem: stem(goneRun), createdAt: 1
        )
        let keptEntry = try writeRecordEntry(
            record(runID: keptRun, finishedAt: 5, items: [item("KEPT_0001.JPG")]), stem: stem(keptRun), createdAt: 5
        )
        let store = makeStore(index: index)
        await store.ingest(from: [goneEntry, keptEntry], destinationRoot: destination.path)
        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "_0001")).count, 2)

        // The person (or a newer copy) removed the file; History no longer lists it.
        try FileManager.default.removeItem(atPath: goneEntry.path)
        await store.ingest(from: [keptEntry], destinationRoot: destination.path)

        XCTAssertEqual(names(try index.search(MediaLookupQuery(nameContains: "_0001"))), ["KEPT_0001.JPG"])
        XCTAssertFalse(index.hasRecord(destinationRoot: destination.path, runID: goneRun))
        XCTAssertFalse(index.isIndexed(
            destinationRoot: destination.path, relativePath: goneEntry.relativePath, fileSize: goneEntry.fileSizeBytes ?? -1
        ))
        XCTAssertTrue(index.hasRecord(destinationRoot: destination.path, runID: keptRun))
        XCTAssertNil(store.statusMessage)
    }

    func testHandDeletedRecordWithASurvivingReceiptKeepsItsCopiedRows() async throws {
        let index = try makeIndex()
        let run = UUID()
        let recordEntry = try writeRecordEntry(
            record(runID: run, items: [item("IMG_0001.JPG")]), stem: stem(run), createdAt: 1
        )
        let receiptEntry = try writeReceiptEntry(runID: run, transfers: [transfer("IMG_0001.JPG")], createdAt: 1)
        let store = makeStore(index: index)
        await store.ingest(from: [receiptEntry, recordEntry], destinationRoot: destination.path)
        XCTAssertFalse(index.isIndexed(
            destinationRoot: destination.path, relativePath: receiptEntry.relativePath, fileSize: receiptEntry.fileSizeBytes ?? -1
        ), "the receipt is skipped while the run has a record")

        // The person deletes the Copy Summary by hand; History now lists only the receipt.
        try FileManager.default.removeItem(atPath: recordEntry.path)
        await store.ingest(from: [receiptEntry], destinationRoot: destination.path)

        let hits = try index.search(MediaLookupQuery(nameContains: "img_0001"))
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.outcome, .copiedVerified)
        XCTAssertEqual(hits.first?.runID, run)
        XCTAssertEqual(hits.first?.receiptRelativePath, receiptEntry.relativePath, "the rows now come from the receipt")
        XCTAssertFalse(index.isIndexed(
            destinationRoot: destination.path, relativePath: recordEntry.relativePath, fileSize: recordEntry.fileSizeBytes ?? -1
        ))
        XCTAssertTrue(index.isIndexed(
            destinationRoot: destination.path, relativePath: receiptEntry.relativePath, fileSize: receiptEntry.fileSizeBytes ?? -1
        ))
        XCTAssertNil(store.statusMessage)
    }

    // AGENTS-INVARIANT: 30
    func testNothingIsForgottenWhenTheDestinationIsUnreachable() async throws {
        let index = try makeIndex()
        let run = UUID()
        let other = UUID()
        let entry = try writeRecordEntry(
            record(runID: run, items: [item("IMG_0001.JPG")]), stem: stem(run), createdAt: 1
        )
        let otherEntry = try writeRecordEntry(
            record(runID: other, finishedAt: 5, items: [item("IMG_0002.JPG")]), stem: stem(other), createdAt: 5
        )
        await makeStore(index: index).ingest(from: [entry, otherEntry], destinationRoot: destination.path)
        let size = entry.fileSizeBytes ?? -1
        // The file really is gone, as it looks when a drive drops off.
        try FileManager.default.removeItem(atPath: entry.path)

        let logs = destination.appendingPathComponent(".organize_logs").path
        let scenarios: [(String, @Sendable (String) -> FilesystemPresence)] = [
            ("the logs folder cannot be read", { path in path == logs ? .inaccessible : .missing }),
            ("the logs folder is missing", { _ in .missing }),
            ("the file cannot be checked", { path in path == logs ? .exists : .inaccessible }),
            ("everything is inaccessible", { _ in .inaccessible }),
        ]
        for (label, answer) in scenarios {
            let store = makeStore(index: index, checker: ScriptedPresenceChecker(answer))
            await store.ingest(from: [otherEntry], destinationRoot: destination.path)

            XCTAssertTrue(index.hasRecord(destinationRoot: destination.path, runID: run), label)
            XCTAssertTrue(index.isIndexed(destinationRoot: destination.path, relativePath: entry.relativePath, fileSize: size), label)
            XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "IMG_0001")).count, 1, label)
            XCTAssertNil(store.statusMessage, label)
        }
    }

    func testUnreadableRecordIsSkippedNotFatal() async throws {
        let index = try makeIndex()
        let badRun = UUID()
        let badURL = destination.appendingPathComponent(".organize_logs/run_outcome_\(stem(badRun)).json")
        try Data("not json at all".utf8).write(to: badURL)
        let badEntry = historyEntry(kind: .runOutcome, url: badURL, createdAt: 5)
        let missingEntry = RunHistoryEntry(
            kind: .runOutcome,
            title: "Copy Summary",
            path: destination.appendingPathComponent(".organize_logs/run_outcome_\(stem(UUID())).json").path,
            relativePath: ".organize_logs/run_outcome_gone.json",
            fileSizeBytes: 100,
            createdAt: date(6)
        )
        let goodRun = UUID()
        let goodEntry = try writeRecordEntry(
            record(runID: goodRun, items: [item("IMG_0001.JPG")]),
            stem: stem(goodRun),
            createdAt: 7
        )
        let store = makeStore(index: index)

        await store.ingest(from: [goodEntry, missingEntry, badEntry], destinationRoot: destination.path)

        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "img_0001")).count, 1)
        XCTAssertFalse(index.isIndexed(
            destinationRoot: destination.path, relativePath: badEntry.relativePath, fileSize: badEntry.fileSizeBytes ?? -1
        ), "an unreadable file is not marked indexed")
        XCTAssertFalse(index.isIndexed(
            destinationRoot: destination.path, relativePath: missingEntry.relativePath, fileSize: 100
        ))
        XCTAssertTrue(index.isIndexed(
            destinationRoot: destination.path, relativePath: goodEntry.relativePath, fileSize: goodEntry.fileSizeBytes ?? -1
        ))
        XCTAssertNil(store.statusMessage, "a bad file is not an index failure")
    }

    func testUnreadableReceiptIsSkippedNotFatal() async throws {
        let index = try makeIndex()
        let badURL = destination.appendingPathComponent(".organize_logs/audit_receipt_20240101_120000_\(UUID().uuidString).json")
        try Data("{ broken".utf8).write(to: badURL)
        let badEntry = historyEntry(kind: .auditReceipt, url: badURL, createdAt: 1)
        let goodEntry = try writeReceiptEntry(runID: UUID(), transfers: [transfer("OLD_0001.JPG")], createdAt: 2)
        let store = makeStore(index: index)

        await store.ingest(from: [badEntry, goodEntry], destinationRoot: destination.path)

        XCTAssertEqual(try index.search(MediaLookupQuery(nameContains: "old_0001")).count, 1)
        XCTAssertFalse(index.isIndexed(
            destinationRoot: destination.path, relativePath: badEntry.relativePath, fileSize: badEntry.fileSizeBytes ?? -1
        ))
    }
}

// MARK: - Test doubles

private final class OpenCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    func increment() { lock.lock(); value += 1; lock.unlock() }
}

private final class RecordingPresenceChecker: FilesystemPresenceChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    private var mains: [Bool] = []
    private let real = POSIXFilesystemPresenceChecker()

    var checkedPaths: [String] { lock.lock(); defer { lock.unlock() }; return paths }
    var callThreadWasMain: [Bool] { lock.lock(); defer { lock.unlock() }; return mains }

    func presence(at path: String) -> FilesystemPresence {
        lock.lock()
        paths.append(path)
        mains.append(Thread.isMainThread)
        lock.unlock()
        return real.presence(at: path)
    }
}

/// Answers each path from a closure, so a test can make a drive look unreachable.
private final class ScriptedPresenceChecker: FilesystemPresenceChecking, @unchecked Sendable {
    private let answer: @Sendable (String) -> FilesystemPresence

    init(_ answer: @escaping @Sendable (String) -> FilesystemPresence) { self.answer = answer }

    func presence(at path: String) -> FilesystemPresence { answer(path) }
}

/// Tracks which destination scopes are open, safely from any thread.
private final class ScopeProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var openRoots: Set<String> = []

    var openCount: Int { lock.lock(); defer { lock.unlock() }; return openRoots.count }

    func isOpen(for path: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return openRoots.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    func open(_ root: String) -> SecurityScopedFolderAccess {
        lock.lock(); openRoots.insert(root); lock.unlock()
        return SecurityScopedFolderAccess(onClose: { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); self.openRoots.remove(root); self.lock.unlock()
        })
    }
}

private final class ScopeObservingChecker: FilesystemPresenceChecking, @unchecked Sendable {
    struct Observation { let path: String; let scopeWasOpenForOwnRoot: Bool }
    private let probe: ScopeProbe
    private let lock = NSLock()
    private var seen: [Observation] = []

    init(probe: ScopeProbe) { self.probe = probe }

    var observations: [Observation] { lock.lock(); defer { lock.unlock() }; return seen }

    func presence(at path: String) -> FilesystemPresence {
        let open = probe.isOpen(for: path)
        lock.lock(); seen.append(Observation(path: path, scopeWasOpenForOwnRoot: open)); lock.unlock()
        return .missing
    }
}

/// Blocks the first check of a path containing `blockedSubstring` until released.
private final class BlockingPresenceChecker: FilesystemPresenceChecking, @unchecked Sendable {
    private let blockedSubstring: String
    private let entered = DispatchSemaphore(value: 0)
    private let gate = DispatchSemaphore(value: 0)

    init(blockedSubstring: String) { self.blockedSubstring = blockedSubstring }

    func presence(at path: String) -> FilesystemPresence {
        if path.contains(blockedSubstring) {
            entered.signal()
            _ = gate.wait(timeout: .now() + 10)
        }
        return .missing
    }

    func waitUntilBlocked() async {
        let entered = self.entered
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                _ = entered.wait(timeout: .now() + 10)
                continuation.resume()
            }
        }
    }

    func release() { gate.signal() }
}
