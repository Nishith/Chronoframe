import Foundation
import SQLite3
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// Store-level coverage for the camera-clock batch (BCL WP-04 / C-04).
///
/// Everything that creates an `UndoManager` is a synchronous test (D-BCL-116):
/// an `UndoManager` created inside an async XCTest method corrupts the Swift
/// task allocator (see the header of `PreviewReviewUndoTests`). The async tests
/// here never bind an undo manager; they drive `applyBatch`, `undoLastBatch`
/// and the store's persistence queue directly.
@MainActor
final class PreviewReviewBatchTests: XCTestCase {
    nonisolated(unsafe) private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PreviewReviewBatchTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        tempDir = nil
        super.tearDown()
    }

    // MARK: - Fixtures

    /// 2024-06-15 12:00:00 UTC.
    private let baseDate = Date(timeIntervalSince1970: 1_718_452_800)

    private func identityRaw(_ number: Int) -> String { "\(1_000 + number)_digest\(number)" }

    private func makeItem(_ number: Int, offset: Int? = 19_800) -> PreviewReviewItem {
        PreviewReviewItem(
            sourcePath: "/src/trip/IMG_\(number).JPG",
            identityRawValue: identityRaw(number),
            resolvedDate: baseDate.addingTimeInterval(TimeInterval(number) * 60),
            dateSource: .photoMetadata,
            dateConfidence: .high,
            plannedDestinationPath: nil,
            status: .ready,
            issues: [],
            bucketTimeZoneOffsetSeconds: offset
        )
    }

    private func makeItems(_ count: Int) -> [PreviewReviewItem] {
        (0..<count).map { makeItem($0) }
    }

    private var context: BatchClockContext {
        BatchClockContext(sourceRoot: "/src", destinationRoot: tempDir.path, folderStructure: .yyyyMMDD)
    }

    private var artifactURL: URL { tempDir.appendingPathComponent("preview_review_test.jsonl") }

    private func writeArtifact(_ items: [PreviewReviewItem]) throws -> String {
        let encoder = JSONEncoder()
        let lines = try items.map { item -> String in
            String(data: try encoder.encode(item), encoding: .utf8) ?? ""
        }
        try lines.joined(separator: "\n").write(to: artifactURL, atomically: true, encoding: .utf8)
        return artifactURL.path
    }

    private func makeLoadedStore(_ items: [PreviewReviewItem]) async throws -> PreviewReviewStore {
        let artifact = try writeArtifact(items)
        let store = PreviewReviewStore()
        await store.load(artifactPath: artifact, destinationRoot: tempDir.path)
        XCTAssertEqual(store.items.count, items.count)
        return store
    }

    private func preview(
        _ store: PreviewReviewStore,
        _ correction: BatchClockCorrection = .shift(seconds: 7_200),
        selection: BatchClockSelection = BatchClockSelection()
    ) -> BatchClockPreview {
        BatchClockPlanner.preview(
            items: store.items,
            selection: selection,
            correction: correction,
            partners: [:],
            context: context
        )
    }

    /// Applies the store's current preview and fails the test when it is refused.
    private func apply(
        _ store: PreviewReviewStore,
        _ correction: BatchClockCorrection
    ) async throws -> BatchClockApplyResult {
        let batchPreview = preview(store, correction)
        let result = await store.applyBatch(batchPreview, correction: correction)
        return try XCTUnwrap(result)
    }

    private func undoNewest(_ store: PreviewReviewStore) async throws -> ReviewOverrideBatchUndoResult {
        let result = await store.undoLastBatch()
        return try XCTUnwrap(result)
    }

    private func withDatabase<T>(_ body: (OrganizerDatabase) throws -> T) throws -> T {
        let database = try OrganizerDatabase(
            url: tempDir.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename)
        )
        defer { database.close() }
        return try body(database)
    }

    private func savedOverride(_ item: PreviewReviewItem) throws -> ReviewOverride? {
        try withDatabase { database in
            try database.loadReviewOverride(
                identity: try XCTUnwrap(FileIdentity(rawValue: try XCTUnwrap(item.identityRawValue))),
                sourcePath: item.sourcePath
            )
        }
    }

    private func overrideCount() throws -> Int {
        try withDatabase { try $0.loadReviewOverrides().count }
    }

    private func ledger() throws -> [ReviewOverrideBatchRecord] {
        try withDatabase { try $0.loadReviewOverrideBatches() }
    }

    // MARK: - Apply

    // AGENTS-INVARIANT: 36
    func testApplyBatchUpdatesLocalItemsAndMarksThePreviewStale() async throws {
        var items = makeItems(3)
        items[1].issues = [.lowConfidenceDate]
        items[1].dateConfidence = .low
        items[1].dateSource = .filename
        items[2].issues = [.conflictingDates]
        items[2].alternativeDate = DateReviewAlternative(date: baseDate, source: .filename)
        items[2].dateConflictAccepted = nil
        let originals = items
        let store = try await makeLoadedStore(items)
        let batchPreview = preview(store, .shift(seconds: 7_200))
        XCTAssertEqual(batchPreview.changeCount, 3)

        let result = await store.applyBatch(batchPreview, correction: .shift(seconds: 7_200))

        let applied = try XCTUnwrap(result)
        XCTAssertEqual(applied.applied, 3)
        XCTAssertTrue(store.isStale)
        XCTAssertNil(store.batchMessage)
        for (index, original) in originals.enumerated() {
            let local = store.items[index]
            let expectedDate = try XCTUnwrap(original.resolvedDate).addingTimeInterval(7_200)
            XCTAssertEqual(local.resolvedDate, expectedDate)
            XCTAssertEqual(local.dateSource, .userOverride)
            XCTAssertEqual(local.dateConfidence, .high)
            XCTAssertTrue(local.issues.isEmpty)
            XCTAssertNil(local.alternativeDate)
            XCTAssertNil(local.dateConflictAccepted)
            // The offset the preview promised travels with the item.
            XCTAssertEqual(local.bucketTimeZoneOffsetSeconds, 19_800)
            // What the sheet showed is what the store now holds.
            let row = try XCTUnwrap(batchPreview.rows.first { $0.sourcePath == original.sourcePath })
            XCTAssertEqual(local.resolvedDate, row.newDate)
            XCTAssertEqual(local.bucketTimeZoneOffsetSeconds, row.bucketTimeZoneOffsetSeconds)
        }

        let saved = try XCTUnwrap(savedOverride(originals[0]))
        XCTAssertEqual(saved.captureDate, store.items[0].resolvedDate)
        XCTAssertEqual(saved.bucketTimeZoneOffsetSeconds, 19_800)
        XCTAssertEqual(saved.batchID, applied.batch.id)
    }

    func testApplyBatchWritesOneBatchAndPublishesItAsLast() async throws {
        let store = try await makeLoadedStore(makeItems(3))
        let correction = BatchClockCorrection.shift(seconds: -3_600)

        let result = await store.applyBatch(preview(store, correction), correction: correction)

        let applied = try XCTUnwrap(result)
        // Compared by id: the ledger returns the stored time, which can differ from the in-memory one in the last bits.
        XCTAssertEqual(store.lastBatch?.id, applied.batch.id)
        XCTAssertEqual(store.lastBatch?.kind, applied.batch.kind)
        XCTAssertEqual(store.lastBatch?.detail, applied.batch.detail)
        XCTAssertEqual(applied.batch.itemCount, 3)
        XCTAssertEqual(applied.batch.kind, "shift")
        XCTAssertNil(applied.batch.undoneAt)
        let decoded = try JSONDecoder().decode(BatchClockCorrection.self, from: Data(applied.batch.detail.utf8))
        XCTAssertEqual(decoded, correction)
        let records = try ledger()
        XCTAssertEqual(records.map(\.id), [applied.batch.id])
        XCTAssertEqual(try overrideCount(), 3)
    }

    func testApplyBatchFailureChangesNothingAndShowsAPlainMessage() async throws {
        let items = makeItems(3)
        let store = try await makeLoadedStore(items)
        let good = preview(store, .shift(seconds: 7_200))
        // The same entry twice breaks the ledger's primary key, so the
        // transaction fails after rows were already written in it.
        let failing = BatchClockPreview(rows: good.rows, entries: good.entries + [good.entries[0]])

        let result = await store.applyBatch(failing, correction: .shift(seconds: 7_200))

        XCTAssertNil(result)
        let message = try XCTUnwrap(store.batchMessage)
        XCTAssertFalse(message.isEmpty)
        XCTAssertFalse(message.localizedCaseInsensitiveContains("SQLite"))
        XCTAssertEqual(store.items, items)
        XCTAssertFalse(store.isStale)
        XCTAssertNil(store.lastBatch)
        XCTAssertEqual(try overrideCount(), 0)
        XCTAssertEqual(try ledger().count, 0)
    }

    func testApplyBatchWithNoDestinationOrNoEntriesChangesNothing() async throws {
        let source = try await makeLoadedStore(makeItems(2))
        let someBatch = preview(source)

        // No destination: a store that never loaded a preview.
        let unloaded = PreviewReviewStore()
        let noDestination = await unloaded.applyBatch(someBatch, correction: .shift(seconds: 7_200))
        XCTAssertNil(noDestination)
        XCTAssertNotNil(unloaded.batchMessage)
        XCTAssertNil(unloaded.lastBatch)

        // No entries: a selection that matches nothing.
        let emptyStore = try await makeLoadedStore(makeItems(2))
        let empty = preview(emptyStore, selection: BatchClockSelection(firstDay: "2999-01-01"))
        XCTAssertTrue(empty.entries.isEmpty)
        let noEntries = await emptyStore.applyBatch(empty, correction: .shift(seconds: 7_200))
        XCTAssertNil(noEntries)
        XCTAssertNotNil(emptyStore.batchMessage)

        // An invalid correction is refused even when entries exist.
        let invalidStore = try await makeLoadedStore(makeItems(2))
        let invalid = await invalidStore.applyBatch(preview(invalidStore), correction: .shift(seconds: Int.max))
        XCTAssertNil(invalid)
        XCTAssertNotNil(invalidStore.batchMessage)

        for store in [emptyStore, invalidStore] {
            XCTAssertFalse(store.isStale)
            XCTAssertEqual(store.items, makeItems(2))
            XCTAssertNil(store.lastBatch)
        }
        XCTAssertEqual(try overrideCount(), 0)
        XCTAssertEqual(try ledger().count, 0)
    }

    func testApplyBatchPrunesToTwentyBatches() async throws {
        let store = try await makeLoadedStore(makeItems(1))
        let correction = BatchClockCorrection.shift(seconds: 60)
        var lastID: UUID?
        for _ in 0..<22 {
            let result = await store.applyBatch(preview(store, correction), correction: correction)
            lastID = result?.batch.id
        }

        let records = try ledger()
        XCTAssertEqual(records.count, 20)
        XCTAssertEqual(records.first?.id, lastID)
        XCTAssertEqual(store.lastBatch?.id, lastID)
    }

    func testCompletingAnApplyRegistersOneNamedUndoStep() throws {
        let items = makeItems(2)
        let store = try makeLoadedStoreSynchronously(items)
        let manager = UndoManager()
        store.undoManager = manager
        let batchPreview = preview(store, .shift(seconds: 7_200))
        let snapshots = Dictionary(uniqueKeysWithValues: store.items.map { ($0.sourcePath, $0) })
        let record = ReviewOverrideBatchRecord(
            id: UUID(), createdAt: Date(), kind: "shift", detail: "{}", itemCount: 2, undoneAt: nil
        )

        store.completeApply(
            BatchClockApplyResult(batch: record, applied: 2),
            snapshots: snapshots,
            rows: batchPreview.rows
        )

        XCTAssertTrue(manager.canUndo)
        XCTAssertEqual(manager.undoActionName, "Fix Camera Clock")
        XCTAssertTrue(store.isStale)
        XCTAssertEqual(store.items[0].resolvedDate, try XCTUnwrap(items[0].resolvedDate).addingTimeInterval(7_200))
        XCTAssertEqual(store.items[0].dateSource, .userOverride)
        XCTAssertEqual(store.items[0].bucketTimeZoneOffsetSeconds, 19_800)
        // Deliberately not undone here: performing the undo enqueues a database
        // write that would outlive this synchronous test.
        manager.removeAllActions()
    }

    // MARK: - Undo

    func testUndoLastBatchRestoresRowsAndPublishesThePreviousBatch() async throws {
        let items = makeItems(3)
        let store = try await makeLoadedStore(items)
        // A hand-made override on item 0, so batch 1 has a row to restore.
        let handDate = baseDate.addingTimeInterval(-86_400)
        await store.saveOverride(for: store.items[0], captureDate: handDate, eventName: nil)
        await store.drainPendingPersists()

        let first = BatchClockCorrection.shift(seconds: 7_200)
        let batch1 = try await apply(store, first)
        XCTAssertEqual(batch1.applied, 3)
        let second = BatchClockCorrection.shift(seconds: 60)
        let batch2 = try await apply(store, second)
        XCTAssertEqual(store.lastBatch?.id, batch2.batch.id)

        let undoTwo = await store.undoLastBatch()

        XCTAssertEqual(undoTwo, ReviewOverrideBatchUndoResult(restored: 3, removed: 0, keptBecauseChanged: 0))
        XCTAssertEqual(store.lastBatch?.id, batch1.batch.id)
        XCTAssertTrue(store.isStale)

        let undoOne = await store.undoLastBatch()

        XCTAssertEqual(undoOne, ReviewOverrideBatchUndoResult(restored: 1, removed: 2, keptBecauseChanged: 0))
        XCTAssertNil(store.lastBatch)
        XCTAssertEqual(try savedOverride(items[0])?.captureDate, handDate)
        XCTAssertNil(try savedOverride(items[1]))
        XCTAssertNil(try savedOverride(items[2]))
        XCTAssertEqual(try ledger().count, 0)
    }

    // AGENTS-INVARIANT: 36
    func testTwoQuickUndoClicksUndoOnlyTheBatchThatWasShown() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        let batch1 = try await apply(store, .shift(seconds: 7_200))
        let batch2 = try await apply(store, .shift(seconds: 60))
        XCTAssertEqual(store.lastBatch?.id, batch2.batch.id)

        // Both clicks happen while the first undo is still queued.
        let first = Task { await store.undoLastBatch() }
        let second = Task { await store.undoLastBatch() }
        let results = [await first.value, await second.value]
        await store.drainPendingPersists()

        XCTAssertEqual(results.compactMap { $0 }.count, 1, "the second click must not undo another batch")
        XCTAssertEqual(try ledger().map(\.id), [batch1.batch.id])
        XCTAssertEqual(store.lastBatch?.id, batch1.batch.id)
    }

    func testUndoButtonIsDisabledWhileBatchWorkIsPending() async throws {
        let store = try await makeLoadedStore(makeItems(2))
        _ = try await apply(store, .shift(seconds: 60))
        await store.drainPendingPersists()
        XCTAssertFalse(store.isBatchWorkPending)

        let undoing = Task { await store.undoLastBatch() }
        var spins = 0
        while !store.isBatchWorkPending, spins < 1_000 {
            await Task.yield()
            spins += 1
        }
        XCTAssertTrue(store.isBatchWorkPending)

        _ = await undoing.value
        await store.drainPendingPersists()
        XCTAssertFalse(store.isBatchWorkPending)
    }

    func testUndoReportsRowsKeptBecauseTheyWereEditedSince() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        let correction = BatchClockCorrection.shift(seconds: 7_200)
        _ = try await apply(store, correction)
        let editedDate = baseDate.addingTimeInterval(999_999)
        await store.saveOverride(for: store.items[0], captureDate: editedDate, eventName: nil)
        await store.drainPendingPersists()

        let result = try await undoNewest(store)

        XCTAssertEqual(result.keptBecauseChanged, 1)
        XCTAssertEqual(result.restored + result.removed, 1)
        XCTAssertEqual(store.items[0].resolvedDate, editedDate)
        XCTAssertEqual(try savedOverride(items[0])?.captureDate, editedDate)
        XCTAssertNil(try savedOverride(items[1]))
        XCTAssertEqual(store.items[1], items[1])
    }

    func testUndoRestoresLocalItemsFromSnapshotsAndMarksThePreviewStale() async throws {
        var items = makeItems(3)
        items[0].issues = [.lowConfidenceDate]
        items[0].dateConfidence = .low
        let store = try await makeLoadedStore(items)
        let correction = BatchClockCorrection.shift(seconds: 7_200)
        _ = try await apply(store, correction)
        XCTAssertNotEqual(store.items, items)

        let result = try await undoNewest(store)

        XCTAssertEqual(result.removed, 3)
        // Whole-item snapshots: the stripped issue and the old source come back.
        XCTAssertEqual(store.items, items)
        XCTAssertFalse(store.rowsAreOutOfDate, "the rows follow the database, so editing goes on")
        XCTAssertTrue(store.isStale)
        XCTAssertNil(store.batchMessage)
    }

    // AGENTS-INVARIANT: 36
    func testLeavingAndReturningToAStalePreviewKeepsItsDatesAndTheCopyGate() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        _ = try await apply(store, .shift(seconds: 7_200))
        let corrected = store.items
        XCTAssertTrue(store.isStale)

        // The Run view's `.task` calls `load` again with the same artifact every time it appears.
        await store.load(artifactPath: artifactURL.path, destinationRoot: tempDir.path)

        XCTAssertTrue(store.isStale, "no rebuild has happened, so the copy must stay blocked")
        XCTAssertEqual(store.items, corrected, "the artifact still holds the pre-batch dates")
        XCTAssertNotNil(store.lastBatch)

        // A real rebuild rewrites the artifact; the next load takes it and lifts the gate.
        var rebuilt = items
        rebuilt[0].resolvedDate = baseDate.addingTimeInterval(500_000)
        _ = try writeArtifact(rebuilt)
        await store.load(artifactPath: artifactURL.path, destinationRoot: tempDir.path)

        XCTAssertFalse(store.isStale)
        XCTAssertEqual(store.items, rebuilt)
    }

    func testUndoAfterRebuildStillRestoresTheDatabaseAndMarksStale() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        let correction = BatchClockCorrection.shift(seconds: 7_200)
        _ = try await apply(store, correction)

        // The user rebuilds the preview: the artifact is rewritten (here with a
        // different date on item 0) and reloaded, which drops the old snapshots.
        var rebuilt = items
        rebuilt[0].resolvedDate = baseDate.addingTimeInterval(500_000)
        let artifact = try writeArtifact(rebuilt)
        await store.load(artifactPath: artifact, destinationRoot: tempDir.path)
        XCTAssertFalse(store.isStale)
        XCTAssertEqual(store.items, rebuilt)
        XCTAssertNotNil(store.lastBatch)

        let result = try await undoNewest(store)

        XCTAssertEqual(result.removed, 2)
        XCTAssertTrue(store.isStale)
        XCTAssertEqual(store.items, rebuilt)
        XCTAssertEqual(try overrideCount(), 0)
        XCTAssertNil(store.lastBatch)
    }

    // AGENTS-INVARIANT: 36
    func testUndoAfterARebuildTakesNoSecondCorrectionUntilTheNextRebuild() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        _ = try await apply(store, .shift(seconds: 7_200))
        // The rebuilt preview is planned with the correction, so its rows hold the corrected dates.
        let artifact = try writeArtifact(store.items)
        await store.load(artifactPath: artifact, destinationRoot: tempDir.path)
        XCTAssertFalse(store.rowsAreOutOfDate)
        _ = try await undoNewest(store)
        XCTAssertTrue(store.rowsAreOutOfDate)

        let second = BatchClockCorrection.shift(seconds: -7_200)
        let result = await store.applyBatch(preview(store, second), correction: second)

        XCTAssertNil(result, "the rows still show the undone dates, so nothing may be computed from them")
        XCTAssertNotNil(store.batchMessage)
        XCTAssertEqual(try overrideCount(), 0)
        XCTAssertTrue(try ledger().isEmpty)
    }

    // AGENTS-INVARIANT: 36
    func testUndoAfterARelaunchRefusesRowEditsUntilARebuiltPreviewIsLoaded() async throws {
        var items = makeItems(2)
        items[0].eventSuggestion = EventSuggestion(
            groupID: "g1", suggestedName: "Trip", source: .sourceFolder, confidence: .high
        )
        items[1].issues = [.conflictingDates]
        items[1].alternativeDate = DateReviewAlternative(date: baseDate, source: .filename)
        let first = try await makeLoadedStore(items)
        _ = try await apply(first, .shift(seconds: 7_200))
        // A new launch: the preview shows the corrected dates and the store remembers nothing.
        var corrected = first.items
        corrected[1].issues = [.conflictingDates]
        corrected[1].alternativeDate = items[1].alternativeDate
        let store = try await makeLoadedStore(corrected)
        _ = try await undoNewest(store)
        XCTAssertTrue(store.rowsAreOutOfDate)

        await store.saveRowEdit(for: store.items[0], pickedDay: baseDate.addingTimeInterval(400_000), eventName: "Trip")
        await store.saveOverride(for: store.items[0], captureDate: store.items[0].resolvedDate, eventName: nil)
        await store.acceptSuggestion(for: store.items[0])
        await store.acceptVisibleSuggestions()
        await store.keepCurrentDate(for: store.items[1])
        await store.drainPendingPersists()

        XCTAssertEqual(try overrideCount(), 0, "no row edit may write a date the undo removed")
        XCTAssertEqual(store.items, corrected)
        XCTAssertTrue(store.isStale)

        // Leaving and returning to the Run view reads the same artifact: still out of date.
        await store.load(artifactPath: artifactURL.path, destinationRoot: tempDir.path)
        await store.acceptSuggestion(for: store.items[0])
        XCTAssertEqual(try overrideCount(), 0)

        // A rebuilt preview lifts it.
        _ = try writeArtifact(items)
        await store.load(artifactPath: artifactURL.path, destinationRoot: tempDir.path)
        XCTAssertFalse(store.rowsAreOutOfDate)
        _ = try await apply(store, .shift(seconds: 60))
        XCTAssertEqual(try overrideCount(), 2)
    }

    func testTheUndoButtonReportsWhatItDidUntilTheNextRebuild() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        _ = try await apply(store, .shift(seconds: 7_200))
        XCTAssertEqual(store.batchNotice, .applied(count: 2))

        let undone = try await undoNewest(store)
        XCTAssertEqual(store.batchNotice, .undone(undone))

        var rebuilt = items
        rebuilt[0].resolvedDate = baseDate.addingTimeInterval(500_000)
        _ = try writeArtifact(rebuilt)
        await store.load(artifactPath: artifactURL.path, destinationRoot: tempDir.path)
        XCTAssertNil(store.batchNotice)
    }

    func testSavingOnlyANewDateLeavesTheSuggestedEventNameUnaccepted() async throws {
        var items = makeItems(1)
        items[0].eventSuggestion = EventSuggestion(
            groupID: "g1", suggestedName: "Trip", source: .sourceFolder, confidence: .high
        )
        let store = try await makeLoadedStore(items)
        let otherDay = try XCTUnwrap(ISO8601DateFormatter().date(from: "2020-02-02T00:00:00Z"))

        // The Event field is pre-filled with the suggestion, and Save passes what it holds.
        await store.saveRowEdit(for: store.items[0], pickedDay: otherDay, eventName: "Trip")

        XCTAssertEqual(try savedOverride(items[0])?.captureDate, otherDay)
        XCTAssertNil(try savedOverride(items[0])?.eventName)
        XCTAssertNil(store.items[0].acceptedEventName)

        // A typed name is saved.
        await store.saveRowEdit(for: store.items[0], pickedDay: otherDay, eventName: "Beach")
        XCTAssertEqual(try savedOverride(items[0])?.eventName, "Beach")

        // With a name already accepted, changing the field to the suggestion is a choice.
        await store.saveRowEdit(for: store.items[0], pickedDay: otherDay, eventName: "Trip")
        XCTAssertEqual(try savedOverride(items[0])?.eventName, "Trip")

        // And an accepted name survives a later date-only save.
        let laterDay = otherDay.addingTimeInterval(86_400)
        await store.saveRowEdit(for: store.items[0], pickedDay: laterDay, eventName: "Trip")
        XCTAssertEqual(try savedOverride(items[0])?.eventName, "Trip")
    }

    func testUndoOnlyTargetsTheNewestBatch() async throws {
        let items = makeItems(1)
        let store = try await makeLoadedStore(items)
        let first = BatchClockCorrection.shift(seconds: 3_600)
        let batch1 = try await apply(store, first)
        let firstDate = try XCTUnwrap(store.items[0].resolvedDate)
        let second = BatchClockCorrection.shift(seconds: 60)
        let batch2 = try await apply(store, second)
        XCTAssertEqual(store.lastBatch?.id, batch2.batch.id)

        _ = try await undoNewest(store)

        XCTAssertEqual(try savedOverride(items[0])?.captureDate, firstDate)
        XCTAssertEqual(try savedOverride(items[0])?.batchID, batch1.batch.id)
        XCTAssertEqual(try ledger().map(\.id), [batch1.batch.id])
        XCTAssertEqual(store.lastBatch?.id, batch1.batch.id)
        XCTAssertEqual(store.items[0].resolvedDate, firstDate)
    }

    func testRefreshLastBatchAfterLoadReadsTheLedger() async throws {
        let items = makeItems(2)
        let identity = try XCTUnwrap(FileIdentity(rawValue: try XCTUnwrap(items[0].identityRawValue)))
        let batchID = UUID()
        let record = try withDatabase { database in
            try database.applyReviewOverrideBatch(
                id: batchID,
                kind: "shift",
                detail: "{}",
                createdAt: Date(),
                entries: [
                    ReviewOverrideBatchEntry(
                        identity: identity,
                        sourcePath: items[0].sourcePath,
                        captureDate: baseDate,
                        bucketTimeZoneOffsetSeconds: nil
                    )
                ]
            )
        }

        let store = try await makeLoadedStore(items)

        XCTAssertEqual(store.lastBatch?.id, record.id)
        XCTAssertEqual(store.lastBatch?.kind, "shift")
        XCTAssertEqual(store.lastBatch?.itemCount, 1)

        // Refreshing after the ledger changes underneath follows it.
        try withDatabase { _ = try $0.undoReviewOverrideBatch(id: batchID, undoneAt: Date()) }
        await store.refreshLastBatch()
        XCTAssertNil(store.lastBatch)
    }

    func testLoadingAPreviewWithoutADatabaseDoesNotCreateOne() async throws {
        let store = try await makeLoadedStore(makeItems(1))

        XCTAssertNil(store.lastBatch)
        let databaseURL = tempDir.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename)
        XCTAssertFalse(FileManager.default.fileExists(atPath: databaseURL.path))
    }

    // MARK: - Interplay with per-item edits

    func testUndoBatchAfterAPerItemUndoStillRestoresThatItem() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        let correction = BatchClockCorrection.shift(seconds: 7_200)
        _ = try await apply(store, correction)
        let afterBatch = store.items[0]

        // The ⌘Z-twice flow: a hand edit, then its per-item undo, which puts
        // the batch's date back (with its offset) on a row no longer tagged.
        await store.saveOverride(for: store.items[0], captureDate: baseDate.addingTimeInterval(555_555), eventName: nil)
        store.applyRestore(afterBatch, actionName: "Edit Review Item")
        await store.drainPendingPersists()
        let restoredRow = try XCTUnwrap(savedOverride(items[0]))
        XCTAssertNil(restoredRow.batchID)
        XCTAssertEqual(restoredRow.bucketTimeZoneOffsetSeconds, 19_800)

        let result = try await undoNewest(store)

        XCTAssertEqual(result.keptBecauseChanged, 0)
        XCTAssertEqual(result.restored + result.removed, 2)
        XCTAssertNil(try savedOverride(items[0]))
        XCTAssertEqual(store.items[0], items[0])
    }

    func testPerItemEditAfterABatchClearsBatchOwnershipOfThatRow() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        let correction = BatchClockCorrection.shift(seconds: 7_200)
        _ = try await apply(store, correction)
        let batchRow = try XCTUnwrap(savedOverride(items[0]))
        XCTAssertNotNil(batchRow.batchID)
        let editedDate = baseDate.addingTimeInterval(777_777)

        await store.saveOverride(for: store.items[0], captureDate: editedDate, eventName: nil)

        let row = try XCTUnwrap(savedOverride(items[0]))
        XCTAssertNil(row.batchID)
        XCTAssertNil(row.bucketTimeZoneOffsetSeconds)
        XCTAssertEqual(row.captureDate, editedDate)
        // The other row is still the batch's.
        XCTAssertNotNil(try savedOverride(items[1])?.batchID)
    }

    // AGENTS-INVARIANT: 36
    func testRowSaveOnTheSameDayKeepsACorrectedDateAndItsOffset() async throws {
        // The row's Save button passes the picker's day as midnight UTC. On a corrected
        // row whose day is unchanged (only an event name added), the corrected time and
        // offset must survive, so the photo keeps its name and day folder.
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        _ = try await apply(store, .shift(seconds: 7_200))
        let corrected = store.items[0]
        let correctedDate = try XCTUnwrap(corrected.resolvedDate)
        let shownDay = ReviewDateDay.utcMidnight(
            of: correctedDate,
            source: corrected.dateSource,
            bucketTimeZoneOffsetSeconds: corrected.bucketTimeZoneOffsetSeconds
        )

        await store.saveRowEdit(for: corrected, pickedDay: shownDay, eventName: "Trip")

        let row = try XCTUnwrap(savedOverride(items[0]))
        XCTAssertEqual(row.captureDate, correctedDate)
        XCTAssertEqual(row.bucketTimeZoneOffsetSeconds, 19_800)
        XCTAssertEqual(row.eventName, "Trip")
    }

    // AGENTS-INVARIANT: 36
    func testRowSaveOnADifferentDayReplacesACorrectedDate() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        _ = try await apply(store, .shift(seconds: 7_200))
        let corrected = store.items[0]
        let otherDay = try XCTUnwrap(ISO8601DateFormatter().date(from: "2020-02-02T00:00:00Z"))

        await store.saveRowEdit(for: corrected, pickedDay: otherDay, eventName: nil)

        let row = try XCTUnwrap(savedOverride(items[0]))
        XCTAssertEqual(row.captureDate, otherDay)
        XCTAssertNil(row.bucketTimeZoneOffsetSeconds, "an entered date has no offset")
    }

    // AGENTS-INVARIANT: 36
    func testSavingABatchDateAgainWithAnEventNameKeepsItsOffset() async throws {
        // Accept Event Name and Accept Visible Events save the row's current date with a name.
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        _ = try await apply(store, .shift(seconds: 7_200))
        let corrected = store.items[0]
        XCTAssertEqual(corrected.bucketTimeZoneOffsetSeconds, 19_800)

        await store.saveOverride(for: corrected, captureDate: corrected.resolvedDate, eventName: "Trip")

        let row = try XCTUnwrap(savedOverride(items[0]))
        XCTAssertEqual(row.captureDate, corrected.resolvedDate)
        XCTAssertEqual(row.bucketTimeZoneOffsetSeconds, 19_800, "the day folder the sheet previewed stays")
        XCTAssertEqual(row.eventName, "Trip")
        XCTAssertEqual(store.items[0].bucketTimeZoneOffsetSeconds, 19_800)

        // The row still holds the batch's date and offset, so undo restores its date and keeps the name.
        let undone = try await undoNewest(store)
        XCTAssertEqual(undone.keptBecauseChanged, 0)
        XCTAssertEqual(try savedOverride(items[0])?.eventName, "Trip")
        XCTAssertNil(try savedOverride(items[0])?.captureDate)
    }

    // AGENTS-INVARIANT: 36
    func testAcceptEventNameOnABatchCorrectedRowKeepsItsOffsetAndDay() async throws {
        // The real Accept Event Name action, not saveOverride: PR #317 review comment on offset-bearing rows.
        var items = makeItems(2)
        items[0].eventSuggestion = EventSuggestion(
            groupID: "g1", suggestedName: "Trip", source: .sourceFolder, confidence: .high
        )
        let store = try await makeLoadedStore(items)
        _ = try await apply(store, .shift(seconds: 7_200))
        let corrected = store.items[0]
        XCTAssertEqual(corrected.dateSource, .userOverride)
        XCTAssertEqual(corrected.bucketTimeZoneOffsetSeconds, 19_800)

        await store.acceptSuggestion(for: corrected)

        let row = try XCTUnwrap(savedOverride(items[0]))
        XCTAssertEqual(row.captureDate, corrected.resolvedDate)
        XCTAssertEqual(row.eventName, "Trip")
        XCTAssertEqual(row.bucketTimeZoneOffsetSeconds, 19_800, "accepting a name must not move the photo's day folder")
        XCTAssertEqual(store.items[0].bucketTimeZoneOffsetSeconds, 19_800)

        let undone = try await undoNewest(store)
        XCTAssertEqual(undone.keptBecauseChanged, 0, "the batch's date fields are still unchanged, so undo restores them")
    }

    func testABatchDateWithoutAnOffsetIsStoredAndShownInUTC() async throws {
        // The Review list shows a date with no offset in the viewer's zone; a batch date says 0 instead.
        let items = [makeItem(0, offset: nil)]
        let store = try await makeLoadedStore(items)
        _ = try await apply(store, .shift(seconds: 7_200))

        XCTAssertEqual(store.items[0].bucketTimeZoneOffsetSeconds, 0)
        XCTAssertEqual(try savedOverride(items[0])?.bucketTimeZoneOffsetSeconds, 0)
        // Undo still recognises the row as the batch's and puts it back.
        let undone = try await undoNewest(store)
        XCTAssertEqual(undone.removed, 1)
        XCTAssertNil(store.items[0].bucketTimeZoneOffsetSeconds)
    }

    func testEnteringANewDateOnABatchRowDropsTheOffset() async throws {
        let items = makeItems(1)
        let store = try await makeLoadedStore(items)
        _ = try await apply(store, .shift(seconds: 7_200))
        let entered = baseDate.addingTimeInterval(400_000)

        await store.saveOverride(for: store.items[0], captureDate: entered, eventName: "Trip")

        XCTAssertNil(try savedOverride(items[0])?.bucketTimeZoneOffsetSeconds)
        XCTAssertNil(store.items[0].bucketTimeZoneOffsetSeconds)
    }

    // AGENTS-INVARIANT: 36
    func testKeepingACorrectedDateKeepsItsOffset() async throws {
        var item = makeItem(0)
        item.dateSource = .userOverride
        item.issues = [.conflictingDates]
        let store = try await makeLoadedStore([item])

        await store.keepCurrentDate(for: store.items[0])

        let row = try XCTUnwrap(savedOverride(item))
        XCTAssertEqual(row.captureDate, item.resolvedDate)
        XCTAssertEqual(row.bucketTimeZoneOffsetSeconds, 19_800)
        XCTAssertTrue(row.dateConflictAccepted)
    }

    // AGENTS-INVARIANT: 36
    func testResetAfterPendingWritesWaitsForAQueuedUndo() async throws {
        // ⌘Z enqueues the database undo without waiting; a rebuild right after must not plan before it lands.
        let items = makeItems(3)
        let store = try await makeLoadedStore(items)
        let result = try await apply(store, .shift(seconds: 7_200))
        XCTAssertEqual(try overrideCount(), 3)

        store.performUndo(of: result.batch)
        await store.resetAfterPendingWrites()

        XCTAssertEqual(try overrideCount(), 0)
        XCTAssertTrue(try ledger().isEmpty)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertFalse(store.isStale)
    }

    // AGENTS-INVARIANT: 36
    func testUndoStepRestoresTheLoadedItemsOnlyAfterTheDatabaseUndoSucceeded() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        let result = try await apply(store, .shift(seconds: 7_200))
        let corrected = store.items

        store.performUndo(of: result.batch)
        XCTAssertEqual(store.items, corrected, "nothing is put back before the database undo has run")
        await store.drainPendingPersists()

        XCTAssertEqual(store.items, items)
        XCTAssertTrue(store.isStale)
        XCTAssertNil(store.lastBatch)
    }

    // AGENTS-INVARIANT: 36
    func testFailedUndoStepLeavesTheScreenMatchingTheDatabase() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        let result = try await apply(store, .shift(seconds: 7_200))
        let corrected = store.items
        // The ledger no longer holds the batch, so the database undo is refused.
        try withDatabase { try $0.pruneReviewOverrideBatches(keepNewest: 0) }

        store.performUndo(of: result.batch)
        await store.drainPendingPersists()

        XCTAssertEqual(store.items, corrected, "the overrides are still in the database, so the screen keeps the corrected dates")
        XCTAssertEqual(try overrideCount(), 2)
        XCTAssertTrue(store.isStale)
        XCTAssertNotNil(store.batchMessage)
    }

    // AGENTS-INVARIANT: 36
    func testABatchThatFinishesAfterAnotherPreviewLoadsLeavesThatPreviewAlone() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        let batchPreview = preview(store, .shift(seconds: 7_200))
        // A second destination whose preview lists files with the same paths.
        let otherRoot = tempDir.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true)
        var otherItems = items
        otherItems[0].resolvedDate = baseDate.addingTimeInterval(900_000)
        let otherArtifact = otherRoot.appendingPathComponent("preview_review_other.jsonl")
        let encoder = JSONEncoder()
        try otherItems.map { String(data: try encoder.encode($0), encoding: .utf8) ?? "" }
            .joined(separator: "\n")
            .write(to: otherArtifact, atomically: true, encoding: .utf8)

        let applying = Task { await store.applyBatch(batchPreview, correction: .shift(seconds: 7_200)) }
        // The apply starts while the other preview is being read, and finishes after it is loaded.
        await store.load(artifactPath: otherArtifact.path, destinationRoot: otherRoot.path)
        let result = await applying.value

        XCTAssertNotNil(result, "the batch is written to the destination it was made for")
        XCTAssertEqual(try ledger().count, 1)
        XCTAssertEqual(store.destinationRoot, otherRoot.path)
        XCTAssertEqual(store.items, otherItems, "the other preview's rows keep their own dates")
        XCTAssertFalse(store.isStale)
        XCTAssertNil(store.lastBatch)
    }

    func testUndoLastBatchRemovesThatBatchsEditMenuUndo() throws {
        let items = makeItems(2)
        let store = try makeLoadedStoreSynchronously(items)
        let manager = UndoManager()
        store.undoManager = manager
        let batchPreview = preview(store, .shift(seconds: 7_200))
        _ = runAsync { await store.applyBatch(batchPreview, correction: .shift(seconds: 7_200)) }
        XCTAssertTrue(manager.canUndo)

        _ = runAsync { await store.undoLastBatch() }

        XCTAssertFalse(manager.canUndo, "⌘Z must not offer to undo a batch already undone with the button")
        XCTAssertFalse(manager.canRedo)
        XCTAssertTrue(try ledger().isEmpty)
    }

    // AGENTS-INVARIANT: 36
    func testTheButtonUndoDropsRowEditStepsThatHoldTheUndoneDate() throws {
        let items = itemsWithSuggestions(2)
        let store = try makeLoadedStoreSynchronously(items)
        let manager = UndoManager()
        store.undoManager = manager
        let batchPreview = preview(store, .shift(seconds: 7_200))
        _ = runAsync { await store.applyBatch(batchPreview, correction: .shift(seconds: 7_200)) }
        // A row edit on a corrected row: its Undo step holds the corrected date.
        _ = runAsync { await store.acceptSuggestion(for: store.items[0]) }
        _ = runAsync { await store.undoLastBatch() }
        XCTAssertNil(try savedOverride(items[0])?.captureDate)

        manager.undo()
        _ = runAsync { await store.drainPendingPersists() }

        XCTAssertNil(try savedOverride(items[0])?.captureDate, "the undone correction came back")
        XCTAssertEqual(store.items[0].dateSource, .photoMetadata)
        XCTAssertFalse(manager.canUndo)
        XCTAssertFalse(manager.canRedo)
    }

    // AGENTS-INVARIANT: 36
    func testAnUndoThatCannotUpdateTheRowsWithdrawsTheEditMenuRedo() throws {
        let store = try makeLoadedStoreSynchronously(makeItems(2))
        let manager = UndoManager()
        store.undoManager = manager
        let first = preview(store, .shift(seconds: 7_200))
        _ = runAsync { await store.applyBatch(first, correction: .shift(seconds: 7_200)) }
        // Rebuild: the next preview is planned with the first correction.
        let artifact = try writeArtifact(store.items)
        let root = tempDir.path
        _ = runAsync { await store.load(artifactPath: artifact, destinationRoot: root) }
        let second = preview(store, .shift(seconds: 60))
        _ = runAsync { await store.applyBatch(second, correction: .shift(seconds: 60)) }
        manager.undo()
        _ = runAsync { await store.drainPendingPersists() }
        XCTAssertTrue(manager.canRedo)

        // The first batch is older than this preview, so its undo cannot update the rows.
        _ = runAsync { await store.undoLastBatch() }

        XCTAssertFalse(manager.canRedo, "Redo would write dates computed with the undone correction")
        XCTAssertFalse(manager.canUndo)
        XCTAssertTrue(try ledger().isEmpty)
        XCTAssertEqual(try overrideCount(), 0)
    }

    // AGENTS-INVARIANT: 36
    func testARedoThatLandsOnAReplacedPreviewKeepsTheCopyGateClosed() throws {
        let items = makeItems(2)
        let store = try makeLoadedStoreSynchronously(items)
        let manager = UndoManager()
        store.undoManager = manager
        let batchPreview = preview(store, .shift(seconds: 7_200))
        _ = runAsync { await store.applyBatch(batchPreview, correction: .shift(seconds: 7_200)) }
        manager.undo()
        _ = runAsync { await store.drainPendingPersists() }

        // Another preview of the same destination, read while the redo is still being written.
        let replacement = tempDir.appendingPathComponent("preview_review_next.jsonl")
        try FileManager.default.copyItem(at: artifactURL, to: replacement)
        let lock = try lockDatabase()
        manager.redo()
        let loaded = expectation(description: "replacement loaded")
        let root = tempDir.path
        Task { @MainActor in
            await store.load(artifactPath: replacement.path, destinationRoot: root)
            loaded.fulfill()
        }
        _ = runAsync {
            while store.artifactPath != replacement.path { try? await Task.sleep(nanoseconds: 5_000_000) }
        }
        unlockDatabase(lock)
        wait(for: [loaded], timeout: 10)
        _ = runAsync { await store.drainPendingPersists() }

        XCTAssertEqual(try overrideCount(), 2, "the redo was written")
        XCTAssertEqual(store.items, items, "the replacement preview does not show it")
        XCTAssertTrue(store.isStale, "so nothing may be copied from it")
        XCTAssertTrue(store.rowsAreOutOfDate, "nor corrected from it")
        XCTAssertNotNil(store.lastBatch)
    }

    func testEditMenuUndoAndRedoReportWhatTheyDid() throws {
        let store = try makeLoadedStoreSynchronously(makeItems(2))
        let manager = UndoManager()
        store.undoManager = manager
        let batchPreview = preview(store, .shift(seconds: 7_200))
        _ = runAsync { await store.applyBatch(batchPreview, correction: .shift(seconds: 7_200)) }
        XCTAssertEqual(store.batchNotice, .applied(count: 2))

        manager.undo()
        _ = runAsync { await store.drainPendingPersists() }
        XCTAssertEqual(
            store.batchNotice,
            .undone(ReviewOverrideBatchUndoResult(restored: 0, removed: 2, keptBecauseChanged: 0))
        )

        manager.redo()
        _ = runAsync {
            for _ in 0..<500 where store.batchNotice != .applied(count: 2) {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        XCTAssertEqual(store.batchNotice, .applied(count: 2))
    }

    // AGENTS-INVARIANT: 36
    func testARedoChosenWhileTheUndoIsStillBeingWrittenCanBeUndoneOnScreen() throws {
        let items = makeItems(2)
        let store = try makeLoadedStoreSynchronously(items)
        let manager = UndoManager()
        store.undoManager = manager
        let batchPreview = preview(store, .shift(seconds: 7_200))
        _ = runAsync { await store.applyBatch(batchPreview, correction: .shift(seconds: 7_200)) }

        // Nothing runs between these two, so the undo write has not landed yet.
        manager.undo()
        manager.redo()
        _ = runAsync {
            for _ in 0..<500 where store.batchNotice != .applied(count: 2) || store.isBatchWorkPending {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        XCTAssertEqual(try overrideCount(), 2, "the redo was written")

        _ = runAsync { await store.undoLastBatch() }

        XCTAssertEqual(try overrideCount(), 0)
        XCTAssertEqual(store.items, items, "the screen shows the dates that are saved")
        XCTAssertFalse(store.rowsAreOutOfDate)
    }

    // AGENTS-INVARIANT: 36
    func testAcceptVisibleEventsDoesNotWriteBackDatesUndoneWhileItRuns() async throws {
        let store = try await makeLoadedStore(itemsWithSuggestions(3))
        store.filter = .all
        _ = try await apply(store, .shift(seconds: 7_200))

        let lock = try lockDatabase()
        let accepting = Task { await store.acceptVisibleSuggestions() }
        await waitUntil { store.hasPendingWrites }
        let undoing = Task { await store.undoLastBatch() }
        await waitUntil { store.isBatchWorkPending }
        unlockDatabase(lock)
        await accepting.value
        _ = await undoing.value
        await store.drainPendingPersists()

        let saved = try withDatabase { try $0.loadReviewOverrides() }
        XCTAssertEqual(saved.filter { $0.captureDate != nil }.count, 0, "the undone dates were written back")
        XCTAssertEqual(saved.compactMap(\.eventName), ["Trip", "Trip", "Trip"])
        XCTAssertEqual(store.items.map(\.dateSource), [.photoMetadata, .photoMetadata, .photoMetadata])
    }

    // AGENTS-INVARIANT: 36
    func testAcceptVisibleEventsKeepsACorrectionAppliedWhileItRuns() async throws {
        let store = try await makeLoadedStore(itemsWithSuggestions(3))
        store.filter = .all
        let batchPreview = preview(store, .shift(seconds: 7_200))

        let lock = try lockExistingDatabase()
        let accepting = Task { await store.acceptVisibleSuggestions() }
        await waitUntil { store.hasPendingWrites }
        let applying = Task { await store.applyBatch(batchPreview, correction: .shift(seconds: 7_200)) }
        await waitUntil { store.isBatchWorkPending }
        unlockDatabase(lock)
        await accepting.value
        _ = await applying.value
        await store.drainPendingPersists()

        for row in store.items {
            XCTAssertEqual(row.dateSource, .userOverride)
            let saved = try savedOverride(row)
            XCTAssertEqual(saved?.captureDate, row.resolvedDate, "the correction was erased from the database")
            XCTAssertEqual(saved?.bucketTimeZoneOffsetSeconds, 19_800)
            XCTAssertEqual(saved?.eventName, "Trip")
        }
    }

    // AGENTS-INVARIANT: 36
    func testAcceptEventDuringAnUndoUsesTheUndoneRow() async throws {
        let items = itemsWithSuggestions(2)
        let store = try await makeLoadedStore(items)
        _ = try await apply(store, .shift(seconds: 7_200))
        let corrected = store.items[0]

        let lock = try lockDatabase()
        let undoing = Task { await store.undoLastBatch() }
        await waitUntil { store.isBatchWorkPending }
        let accepting = Task { await store.acceptSuggestion(for: corrected) }
        await settle()
        unlockDatabase(lock)
        _ = await undoing.value
        await accepting.value
        await store.drainPendingPersists()

        XCTAssertNil(try savedOverride(items[0])?.captureDate, "the undone date was written back")
        XCTAssertEqual(try savedOverride(items[0])?.eventName, "Trip")
        XCTAssertEqual(store.items[0].dateSource, .photoMetadata)
        XCTAssertEqual(store.items[0].resolvedDate, items[0].resolvedDate)
    }

    // AGENTS-INVARIANT: 36
    func testRowSaveDuringAnUndoDoesNotWriteTheUndoneDateBack() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        _ = try await apply(store, .shift(seconds: 7_200))
        let corrected = store.items[0]

        let lock = try lockDatabase()
        let undoing = Task { await store.undoLastBatch() }
        await waitUntil { store.isBatchWorkPending }
        let saving = Task { await store.saveRowEdit(for: corrected, pickedDay: self.baseDate, eventName: "Beach") }
        await settle()
        unlockDatabase(lock)
        _ = await undoing.value
        await saving.value
        await store.drainPendingPersists()

        let saved = try savedOverride(items[0])
        XCTAssertNotEqual(saved?.captureDate, corrected.resolvedDate, "the undone date was written back")
        // What Save does on an uncorrected row: it writes the picked day.
        XCTAssertEqual(saved?.captureDate, ReviewDateDay.utcMidnight(of: baseDate, in: TimeZone(secondsFromGMT: 0)!))
    }

    // AGENTS-INVARIANT: 36
    func testKeepThisDateDuringACorrectionDoesNotEraseIt() async throws {
        var items = makeItems(2)
        items[0].issues = [.conflictingDates]
        items[0].alternativeDate = DateReviewAlternative(date: baseDate, source: .filename)
        let store = try await makeLoadedStore(items)
        let batchPreview = preview(store, .shift(seconds: 7_200))
        let conflicting = store.items[0]

        let lock = try lockExistingDatabase()
        let applying = Task { await store.applyBatch(batchPreview, correction: .shift(seconds: 7_200)) }
        await waitUntil { store.isBatchWorkPending }
        let keeping = Task { await store.keepCurrentDate(for: conflicting) }
        await settle()
        unlockDatabase(lock)
        _ = await applying.value
        await keeping.value
        await store.drainPendingPersists()

        XCTAssertEqual(try savedOverride(items[0])?.captureDate, store.items[0].resolvedDate)
        XCTAssertEqual(try savedOverride(items[0])?.bucketTimeZoneOffsetSeconds, 19_800)
    }

    // AGENTS-INVARIANT: 36
    func testSavingACorrectedDateWhileTheCorrectionIsBeingWrittenKeepsItsOffset() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        let batchPreview = preview(store, .shift(seconds: 7_200))
        let newDate = try XCTUnwrap(items[0].resolvedDate).addingTimeInterval(7_200)

        let lock = try lockExistingDatabase()
        let applying = Task { await store.applyBatch(batchPreview, correction: .shift(seconds: 7_200)) }
        await waitUntil { store.isBatchWorkPending }
        let saving = Task { await store.saveOverride(for: items[0], captureDate: newDate, eventName: "Beach") }
        await settle()
        unlockDatabase(lock)
        _ = await applying.value
        await saving.value
        await store.drainPendingPersists()

        XCTAssertEqual(try savedOverride(items[0])?.bucketTimeZoneOffsetSeconds, 19_800)
        XCTAssertEqual(store.items[0].bucketTimeZoneOffsetSeconds, 19_800)
    }

    // AGENTS-INVARIANT: 36
    func testARowEditStillWaitingWhenAnotherPreviewLoadsIsDropped() async throws {
        let items = makeItems(2)
        let store = try await makeLoadedStore(items)
        let batchPreview = preview(store, .shift(seconds: 7_200))
        let otherRoot = tempDir.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true)
        let otherArtifact = otherRoot.appendingPathComponent("preview_review_other.jsonl")
        try FileManager.default.copyItem(at: artifactURL, to: otherArtifact)

        let lock = try lockExistingDatabase()
        let applying = Task { await store.applyBatch(batchPreview, correction: .shift(seconds: 7_200)) }
        await waitUntil { store.isBatchWorkPending }
        let saving = Task { await store.saveOverride(for: items[0], captureDate: self.baseDate, eventName: nil) }
        await settle()
        let loading = Task { await store.load(artifactPath: otherArtifact.path, destinationRoot: otherRoot.path) }
        await waitUntil { store.destinationRoot == otherRoot.path }
        unlockDatabase(lock)
        _ = await applying.value
        await saving.value
        await loading.value
        await store.drainPendingPersists()

        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: otherRoot.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename).path
            ),
            "an edit made on one preview was written to another destination"
        )
        XCTAssertEqual(store.items, items)
    }

    /// Creates the database first: the store cannot open a locked file that has
    /// no tables yet, so its write would fail instead of waiting.
    private func lockExistingDatabase() throws -> OpaquePointer {
        try withDatabase { _ in }
        return try lockDatabase()
    }

    private func itemsWithSuggestions(_ count: Int) -> [PreviewReviewItem] {
        var items = makeItems(count)
        for index in items.indices {
            items[index].eventSuggestion = EventSuggestion(
                groupID: "g", suggestedName: "Trip", source: .sourceFolder, confidence: .high
            )
        }
        return items
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        for _ in 0..<1_000 {
            if condition() { break }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    /// Lets a task just created run up to its first wait.
    private func settle() async {
        try? await Task.sleep(nanoseconds: 50_000_000)
    }

    /// Holds the database's write lock, so a queued batch write waits until it is released.
    private func lockDatabase() throws -> OpaquePointer {
        var handle: OpaquePointer?
        let path = tempDir.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename).path
        XCTAssertEqual(sqlite3_open(path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        XCTAssertEqual(sqlite3_exec(database, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        return database
    }

    private func unlockDatabase(_ database: OpaquePointer) {
        XCTAssertEqual(sqlite3_exec(database, "COMMIT", nil, nil, nil), SQLITE_OK)
        sqlite3_close(database)
    }

    // MARK: - Synchronous helpers (undo manager tests)

    private final class Box<T> { var value: T? }

    private func runAsync<T>(
        timeout: TimeInterval = 5,
        _ operation: @escaping @MainActor () async -> T
    ) -> T? {
        let expectation = expectation(description: "async-op")
        let box = Box<T>()
        Task { @MainActor in
            box.value = await operation()
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: timeout)
        return box.value
    }

    private func makeLoadedStoreSynchronously(_ items: [PreviewReviewItem]) throws -> PreviewReviewStore {
        let artifact = try writeArtifact(items)
        let store = PreviewReviewStore()
        let root = tempDir.path
        _ = runAsync { await store.load(artifactPath: artifact, destinationRoot: root) }
        XCTAssertEqual(store.items.count, items.count)
        return store
    }
}
