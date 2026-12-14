import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// Store-level coverage for Undo in Preview Triage (PR B).
///
/// The regression this guards against: an undo that re-runs the forward
/// transform (which is lossy — it strips `.unknownDate`/`.lowConfidenceDate`
/// issues) or restores a stale field snapshot. The fix restores a *whole-item*
/// snapshot, so these tests assert a full round-trip including the stripped
/// issues coming back.
///
/// Note on scope: the `UndoManager` wiring itself (⌘Z → `applyRestore`) is
/// exercised manually, not here. Calling `UndoManager` from inside an `async`
/// XCTest task corrupts the Swift task allocator via `XCTSwiftErrorObservation`
/// — an XCTest harness artifact unrelated to the app's run loop. We therefore
/// drive the restore primitive directly, which is where the real logic lives.
@MainActor
final class PreviewReviewUndoTests: XCTestCase {
    // Touched only from setUp/tearDown and serially-run test bodies, so it does
    // not need the class's MainActor isolation; opting out keeps the synchronous
    // XCTest setUp/tearDown overrides (which must stay nonisolated) able to reach it.
    nonisolated(unsafe) private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PreviewReviewUndoTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        tempDir = nil
        super.tearDown()
    }

    private final class Box<T> { var value: T? }

    /// Runs an async, MainActor-isolated operation to completion by pumping the
    /// run loop, so the enclosing test method can stay synchronous.
    @discardableResult
    private func runAsync<T>(
        timeout: TimeInterval = 5,
        _ operation: @escaping @MainActor () async -> T
    ) -> T {
        let expectation = expectation(description: "async-op")
        let box = Box<T>()
        Task { @MainActor in
            box.value = await operation()
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: timeout)
        return box.value!
    }

    private func makeItem() -> PreviewReviewItem {
        PreviewReviewItem(
            sourcePath: "/src/IMG_0001.HEIC",
            identityRawValue: "1024_deadbeefcafe",
            resolvedDate: Date(timeIntervalSince1970: 1_000_000),
            dateSource: .unknown,
            dateConfidence: .low,
            plannedDestinationPath: nil,
            status: .ready,
            issues: [.unknownDate]
        )
    }

    private func writeArtifact(_ items: [PreviewReviewItem]) throws -> String {
        let url = tempDir.appendingPathComponent("preview_review_test.jsonl")
        let encoder = JSONEncoder()
        let lines = try items.map { item -> String in
            String(data: try encoder.encode(item), encoding: .utf8)!
        }
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    /// Loads a store with one item and no UndoManager bound (so the restore
    /// primitive can be exercised without the async/UndoManager harness crash).
    private func makeLoadedStore(_ item: PreviewReviewItem) throws -> PreviewReviewStore {
        let artifact = try writeArtifact([item])
        let store = PreviewReviewStore()
        let root = tempDir.path
        runAsync { await store.load(artifactPath: artifact, destinationRoot: root) }
        XCTAssertEqual(store.items.count, 1)
        return store
    }

    func testRestoreSwapsWholeSnapshotBringingBackStrippedIssues() throws {
        let original = makeItem()
        let store = try makeLoadedStore(original)

        // Simulate the post-edit item the forward transform produces: a user
        // override with the date issue stripped.
        var edited = original
        edited.resolvedDate = Date(timeIntervalSince1970: 2_000_000)
        edited.dateSource = .userOverride
        edited.dateConfidence = .high
        edited.issues = []
        edited.acceptedEventName = "Trip"

        store.applyRestore(edited, actionName: "Edit Review Item")
        XCTAssertEqual(store.items[0], edited)

        // Restoring the original must bring back the .unknownDate issue — a
        // lossy, transform-based inverse could not do this.
        store.applyRestore(original, actionName: "Edit Review Item")
        XCTAssertEqual(store.items[0], original)
        XCTAssertTrue(store.items[0].issues.contains(.unknownDate))
        XCTAssertEqual(store.items[0].dateSource, .unknown)

        runAsync { await store.drainPendingPersists() }
    }

    func testForwardSaveAppliesTheExpectedTransform() throws {
        let store = try makeLoadedStore(makeItem())
        let d1 = Date(timeIntervalSince1970: 2_000_000)

        runAsync { await store.saveOverride(for: store.items[0], captureDate: d1, eventName: "Birthday") }

        XCTAssertEqual(store.items[0].resolvedDate, d1)
        XCTAssertEqual(store.items[0].dateSource, .userOverride)
        XCTAssertEqual(store.items[0].dateConfidence, .high)
        XCTAssertFalse(store.items[0].issues.contains(.unknownDate))
        XCTAssertEqual(store.items[0].acceptedEventName, "Birthday")
        XCTAssertTrue(store.isStale)
        XCTAssertNil(store.errorMessage)

        runAsync { await store.drainPendingPersists() }
    }

    func testChoosingAlternativeDateAppliesUserOverrideAndClearsConflict() throws {
        var conflict = makeItem()
        let metadataDate = Date(timeIntervalSince1970: 1_000_000)
        let filenameDate = Date(timeIntervalSince1970: 2_000_000)
        conflict.resolvedDate = metadataDate
        conflict.dateSource = .photoMetadata
        conflict.dateConfidence = .high
        conflict.issues = [.conflictingDates]
        conflict.alternativeDate = DateReviewAlternative(date: filenameDate, source: .filename)
        let store = try makeLoadedStore(conflict)
        XCTAssertTrue(store.filteredItems.contains(where: { $0.sourcePath == conflict.sourcePath }))
        store.filter = .conflictingDates
        XCTAssertEqual(store.filteredItems.map(\.sourcePath), [conflict.sourcePath])

        runAsync {
            await store.saveOverride(
                for: store.items[0],
                captureDate: try! XCTUnwrap(store.items[0].alternativeDate?.date),
                eventName: nil,
                actionName: "Use Alternative Date"
            )
        }

        XCTAssertEqual(store.items[0].resolvedDate, filenameDate)
        XCTAssertEqual(store.items[0].dateSource, .userOverride)
        XCTAssertEqual(store.items[0].dateConfidence, .high)
        XCTAssertFalse(store.items[0].issues.contains(.conflictingDates))
        XCTAssertNil(store.items[0].alternativeDate)
        XCTAssertFalse(store.items[0].needsAttention)
        runAsync { await store.drainPendingPersists() }
    }

    private func makeConflictItem(alternative: DateReviewAlternative? = nil) -> PreviewReviewItem {
        var conflict = makeItem()
        conflict.resolvedDate = Date(timeIntervalSince1970: 1_000_000)
        conflict.dateSource = .photoMetadata
        conflict.dateConfidence = .high
        conflict.issues = [.conflictingDates]
        conflict.alternativeDate = alternative
        conflict.plannedDestinationPath = "/dst/1970/01/12/IMG_0001.HEIC"
        conflict.bucketTimeZoneOffsetSeconds = 19_800
        return conflict
    }

    private func savedOverride(for item: PreviewReviewItem) throws -> ReviewOverride? {
        let database = try OrganizerDatabase(
            url: tempDir.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename)
        )
        defer { database.close() }
        return try database.loadReviewOverride(
            identity: try XCTUnwrap(FileIdentity(rawValue: try XCTUnwrap(item.identityRawValue))),
            sourcePath: item.sourcePath
        )
    }

    func testKeepingTheDateClearsConflictWithoutChangingDateOrDestinationAndPersists() throws {
        // No alternative: before this action the row could only be cleared by
        // entering a date override.
        let conflict = makeConflictItem()
        let store = try makeLoadedStore(conflict)

        runAsync { await store.keepCurrentDate(for: store.items[0]) }

        var expected = conflict
        expected.issues = []
        expected.dateConflictAccepted = true
        XCTAssertEqual(store.items[0], expected)
        XCTAssertFalse(store.items[0].needsAttention)
        XCTAssertTrue(store.isStale)
        XCTAssertNil(store.errorMessage)

        let saved = try XCTUnwrap(savedOverride(for: conflict))
        XCTAssertTrue(saved.dateConflictAccepted)
        XCTAssertNil(saved.captureDate)
        XCTAssertNil(saved.eventName)
    }

    func testKeepingTheDateDropsTheAlternativeAndKeepsAnAcceptedEventName() throws {
        var conflict = makeConflictItem(
            alternative: DateReviewAlternative(date: Date(timeIntervalSince1970: 2_000_000), source: .filename)
        )
        conflict.acceptedEventName = "Trip"
        let store = try makeLoadedStore(conflict)

        runAsync { await store.keepCurrentDate(for: store.items[0]) }

        XCTAssertEqual(store.items[0].resolvedDate, conflict.resolvedDate)
        XCTAssertEqual(store.items[0].dateSource, .photoMetadata)
        XCTAssertNil(store.items[0].alternativeDate)
        XCTAssertFalse(store.items[0].issues.contains(.conflictingDates))
        let saved = try XCTUnwrap(savedOverride(for: conflict))
        XCTAssertTrue(saved.dateConflictAccepted)
        XCTAssertEqual(saved.eventName, "Trip")
    }

    func testKeepingTheDateIsANoOpForRowsWithoutAConflict() throws {
        let store = try makeLoadedStore(makeItem())
        let before = store.items[0]

        runAsync { await store.keepCurrentDate(for: store.items[0]) }

        XCTAssertEqual(store.items[0], before)
        XCTAssertFalse(store.isStale)
        XCTAssertNil(try savedOverride(for: before))
    }

    func testUndoingKeepRestoresTheConflictAndRedoClearsItAgain() throws {
        let conflict = makeConflictItem(
            alternative: DateReviewAlternative(date: Date(timeIntervalSince1970: 2_000_000), source: .filename)
        )
        let store = try makeLoadedStore(conflict)
        runAsync { await store.keepCurrentDate(for: store.items[0]) }
        let kept = store.items[0]

        // Undo: the whole-item snapshot comes back and the saved decision goes.
        store.applyRestore(conflict, actionName: "Keep This Date")
        XCTAssertEqual(store.items[0], conflict)
        XCTAssertTrue(store.items[0].needsAttention)
        runAsync { await store.drainPendingPersists() }
        XCTAssertNil(try savedOverride(for: conflict))

        // Redo.
        store.applyRestore(kept, actionName: "Keep This Date")
        XCTAssertEqual(store.items[0], kept)
        runAsync { await store.drainPendingPersists() }
        XCTAssertEqual(try savedOverride(for: conflict)?.dateConflictAccepted, true)
    }

    func testAcceptingAnEventNameAfterKeepDoesNotBringTheConflictBack() throws {
        var conflict = makeConflictItem()
        conflict.eventSuggestion = EventSuggestion(
            groupID: "g1", suggestedName: "Trip", source: .sourceFolder, confidence: .medium
        )
        let store = try makeLoadedStore(conflict)
        runAsync { await store.keepCurrentDate(for: store.items[0]) }

        runAsync { await store.acceptSuggestion(for: store.items[0]) }

        let saved = try XCTUnwrap(savedOverride(for: conflict))
        XCTAssertTrue(saved.dateConflictAccepted)
        XCTAssertEqual(saved.eventName, "Trip")
        XCTAssertNil(saved.captureDate)
    }

    func testEnteringADateAfterKeepReplacesTheKeptDecision() throws {
        let store = try makeLoadedStore(makeConflictItem())
        runAsync { await store.keepCurrentDate(for: store.items[0]) }
        let entered = Date(timeIntervalSince1970: 3_000_000)

        runAsync { await store.saveOverride(for: store.items[0], captureDate: entered, eventName: nil) }

        XCTAssertNil(store.items[0].dateConflictAccepted)
        let saved = try XCTUnwrap(savedOverride(for: store.items[0]))
        XCTAssertFalse(saved.dateConflictAccepted)
        XCTAssertEqual(saved.captureDate, entered)
    }

    func testRestoringAUserOverrideItemKeepsItsTimeZoneOffset() throws {
        // A camera-clock batch leaves user-override items carrying the offset
        // they bucket under; restoring one (a per-item undo) must write it back
        // rather than silently re-bucketing the item by its UTC day.
        var batchItem = makeItem()
        batchItem.resolvedDate = Date(timeIntervalSince1970: 2_000_000)
        batchItem.dateSource = .userOverride
        batchItem.dateConfidence = .high
        batchItem.issues = []
        batchItem.bucketTimeZoneOffsetSeconds = 19_800
        let store = try makeLoadedStore(makeItem())

        store.applyRestore(batchItem, actionName: "Edit Review Item")
        runAsync { await store.drainPendingPersists() }

        let saved = try XCTUnwrap(savedOverride(for: batchItem))
        XCTAssertEqual(saved.captureDate, batchItem.resolvedDate)
        XCTAssertEqual(saved.bucketTimeZoneOffsetSeconds, 19_800)
        XCTAssertNil(saved.batchID)
    }

    func testAcceptSuggestionWithNoSuggestionIsANoOp() throws {
        let store = try makeLoadedStore(makeItem())
        let before = store.items[0]

        runAsync { await store.acceptSuggestion(for: store.items[0]) }

        XCTAssertEqual(store.items[0], before)
        runAsync { await store.drainPendingPersists() }
    }

    // MARK: - Row Save path (CR #272 Keep-then-Save, CR #261 time zone)

    private func utc(_ iso: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: iso))
    }

    func testSavingAnEventNameAfterKeepKeepsTheDateTheBucketAndTheDestination() throws {
        // Offset EXIF date: 2026-01-01 02:00 +05:30 is 2025-12-31 20:30 UTC. It shows (and
        // files) as Jan 1; an override would re-bucket it to Dec 31 by its UTC day.
        var conflict = makeConflictItem()
        conflict.resolvedDate = try utc("2025-12-31T20:30:00Z")
        conflict.bucketTimeZoneOffsetSeconds = 19_800
        let store = try makeLoadedStore(conflict)
        runAsync { await store.keepCurrentDate(for: store.items[0]) }
        // What the row's DatePicker holds: the day on the row, as midnight UTC.
        let picker = try utc("2026-01-01T00:00:00Z")

        runAsync { await store.saveRowEdit(for: store.items[0], pickedDay: picker, eventName: "Trip") }

        let item = store.items[0]
        XCTAssertEqual(item.resolvedDate, conflict.resolvedDate)
        XCTAssertEqual(item.dateSource, .photoMetadata)
        XCTAssertEqual(item.bucketTimeZoneOffsetSeconds, 19_800)
        XCTAssertEqual(item.dateConflictAccepted, true)
        XCTAssertEqual(item.acceptedEventName, "Trip")
        XCTAssertEqual(item.plannedDestinationPath, conflict.plannedDestinationPath)
        let saved = try XCTUnwrap(savedOverride(for: item))
        XCTAssertNil(saved.captureDate)
        XCTAssertTrue(saved.dateConflictAccepted)
        XCTAssertEqual(saved.eventName, "Trip")
    }

    func testSavingAnEventNameKeepsAnEarlierEnteredDate() throws {
        // A row that is not kept: Save with the shown day unchanged still writes that
        // day, so an earlier entered date is not dropped back to the file's own date.
        let store = try makeLoadedStore(makeConflictItem())
        let entered = try utc("2019-07-20T00:00:00Z")
        runAsync { await store.saveRowEdit(for: store.items[0], pickedDay: entered, eventName: nil) }

        runAsync { await store.saveRowEdit(for: store.items[0], pickedDay: entered, eventName: "Trip") }

        let item = store.items[0]
        XCTAssertEqual(item.resolvedDate, entered)
        XCTAssertEqual(item.dateSource, .userOverride)
        XCTAssertEqual(item.acceptedEventName, "Trip")
        XCTAssertEqual(try savedOverride(for: item)?.captureDate, entered)
    }

    func testSavingADifferentPickedDayWritesAUTCMidnightOverride() throws {
        let store = try makeLoadedStore(makeConflictItem())
        let picked = try utc("2019-07-20T00:00:00Z")

        runAsync { await store.saveRowEdit(for: store.items[0], pickedDay: picked, eventName: nil) }

        let item = store.items[0]
        XCTAssertEqual(item.resolvedDate, picked)
        XCTAssertEqual(item.dateSource, .userOverride)
        XCTAssertNil(item.bucketTimeZoneOffsetSeconds)
        XCTAssertEqual(try savedOverride(for: item)?.captureDate, picked)
        XCTAssertEqual(DateClassification.bucket(for: picked), "2019-07-20")
    }

    func testFilenameAlternativeAndPickerAgreeOnTheCalendarDayWestOfUTC() throws {
        // IMG_20190714: the filename parser yields midnight UTC. In Los Angeles that
        // instant is Jul 13 17:00 local, which is what the old row showed.
        let filenameDate = try utc("2019-07-14T00:00:00Z")
        let losAngeles = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        var local = Calendar(identifier: .gregorian)
        local.timeZone = losAngeles
        XCTAssertEqual(local.component(.day, from: filenameDate), 13)

        // The value saved for "Use Filename Date" buckets into the filename's day...
        let stored = ReviewDateDay.utcMidnight(of: filenameDate, source: .filename)
        XCTAssertEqual(stored, filenameDate)
        XCTAssertEqual(DateClassification.bucket(for: stored), "2019-07-14")

        // ...and after the save the row shows, and the picker holds, that same day.
        var conflict = makeConflictItem(alternative: DateReviewAlternative(date: filenameDate, source: .filename))
        conflict.bucketTimeZoneOffsetSeconds = nil
        let store = try makeLoadedStore(conflict)
        runAsync {
            await store.saveOverride(for: store.items[0], captureDate: stored, eventName: nil, actionName: "Use Alternative Date")
        }
        let item = store.items[0]
        let shown = ReviewDateDay.utcMidnight(
            of: try XCTUnwrap(item.resolvedDate),
            source: item.dateSource,
            bucketTimeZoneOffsetSeconds: item.bucketTimeZoneOffsetSeconds
        )
        XCTAssertEqual(shown, filenameDate)

        // Picking Jul 20 afterwards files under Jul 20, not Jul 21 (the old local-time
        // picker value 17:00 PDT on Jul 20 is Jul 21 00:00Z).
        let picked = try utc("2019-07-20T00:00:00Z")
        runAsync { await store.saveRowEdit(for: store.items[0], pickedDay: picked, eventName: nil) }
        XCTAssertEqual(DateClassification.bucket(for: try XCTUnwrap(store.items[0].resolvedDate)), "2019-07-20")
        runAsync { await store.drainPendingPersists() }
    }

    func testUTCMidnightOfNormalizesAnyInstantToTheDayOnTheRowInAnyZone() throws {
        let instant = try utc("2026-01-01T02:00:00+05:00")  // 2025-12-31 21:00Z
        XCTAssertEqual(
            ReviewDateDay.utcMidnight(of: instant, source: .photoMetadata, bucketTimeZoneOffsetSeconds: 18_000),
            try utc("2026-01-01T00:00:00Z")
        )
        XCTAssertEqual(
            ReviewDateDay.utcMidnight(of: instant, source: .photoMetadata),
            try utc("2025-12-31T00:00:00Z")
        )
        // A legacy override saved at 17:00 PDT is the planner's UTC day, Jul 21.
        XCTAssertEqual(
            ReviewDateDay.utcMidnight(of: try utc("2019-07-21T00:00:00Z"), source: .userOverride),
            try utc("2019-07-21T00:00:00Z")
        )
    }

    // CF-29: Switching destinations / reloading / resetting PreviewReviewStore must
    // clear UndoManager registrations so ⌘Z never writes Dest A's override into Dest B.
    func testLoadAndResetClearUndoManagerPreventingCrossDestinationWrites() throws {
        let destA = tempDir.appendingPathComponent("DestA", isDirectory: true)
        let destB = tempDir.appendingPathComponent("DestB", isDirectory: true)
        try FileManager.default.createDirectory(at: destA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destB, withIntermediateDirectories: true)

        let itemA = makeItem()
        var itemB = makeItem()
        itemB.sourcePath = "/src/IMG_0002.HEIC"
        itemB.identityRawValue = "2048_cafebabedead"

        let artifactA = destA.appendingPathComponent("previewA.jsonl")
        let artifactB = destB.appendingPathComponent("previewB.jsonl")
        let encoder = JSONEncoder()
        try String(data: encoder.encode(itemA), encoding: .utf8)!.write(to: artifactA, atomically: true, encoding: .utf8)
        try String(data: encoder.encode(itemB), encoding: .utf8)!.write(to: artifactB, atomically: true, encoding: .utf8)

        let store = PreviewReviewStore()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        store.undoManager = undoManager

        runAsync { await store.load(artifactPath: artifactA.path, destinationRoot: destA.path) }
        undoManager.beginUndoGrouping()
        runAsync {
            await store.saveOverride(
                for: store.items[0],
                captureDate: Date(timeIntervalSince1970: 2_000_000),
                eventName: "TripA"
            )
        }
        undoManager.endUndoGrouping()
        XCTAssertTrue(undoManager.canUndo)

        // Switching to Destination B must drop Destination A's undo registrations.
        runAsync { await store.load(artifactPath: artifactB.path, destinationRoot: destB.path) }
        XCTAssertFalse(undoManager.canUndo, "Loading a new preview must clear prior destination undo history")

        undoManager.undo()
        runAsync { await store.drainPendingPersists() }
        let dbBURL = destB.appendingPathComponent(".organize_cache.db")
        if FileManager.default.fileExists(atPath: dbBURL.path) {
            let dbB = try OrganizerDatabase(url: dbBURL)
            let leaked = try dbB.loadReviewOverride(
                identity: FileIdentity(rawValue: itemA.identityRawValue!)!,
                sourcePath: itemA.sourcePath
            )
            XCTAssertNil(leaked, "Undo from Destination A must never write into Destination B's DB")
        }

        // Edit in Dest B, then reset() must also clear undoManager.
        undoManager.beginUndoGrouping()
        runAsync {
            await store.saveOverride(
                for: store.items[0],
                captureDate: Date(timeIntervalSince1970: 3_000_000),
                eventName: "TripB"
            )
        }
        undoManager.endUndoGrouping()
        XCTAssertTrue(undoManager.canUndo)

        store.reset()
        XCTAssertFalse(undoManager.canUndo, "reset() must clear registered undo actions")
        runAsync { await store.drainPendingPersists() }
    }

    // CF-30: Starting an async batch undo must mark isStale synchronously before
    // the detached SQLite write finishes so Start Copying cannot race it.
    func testPerformUndoMarksPreviewStaleSynchronouslyBeforeDatabaseWriteCompletes() throws {
        let store = try makeLoadedStore(makeItem())
        XCTAssertFalse(store.isStale)
        let batch = ReviewOverrideBatchRecord(
            id: UUID(),
            createdAt: Date(),
            kind: "shift",
            detail: "{}",
            itemCount: 1,
            undoneAt: nil
        )
        store.performUndo(of: batch)
        XCTAssertTrue(
            store.isStale,
            "isStale must flip synchronously before async SQLite write completes"
        )
        runAsync { await store.drainPendingPersists() }
        // Negative: because the unknown batch failed to undo and no prior edit was
        // confirmed stale, isStale reverts to false once the failed write settles.
        XCTAssertFalse(
            store.isStale,
            "A failed write when no prior edit succeeded should not leave preview permanently stale"
        )

        // Positive: once an edit succeeds (confirmedStale), a subsequent failed write
        // must keep isStale == true.
        runAsync {
            await store.saveOverride(
                for: store.items[0],
                captureDate: Date(timeIntervalSince1970: 2_000_000),
                eventName: "Kept"
            )
        }
        XCTAssertTrue(store.isStale)
        store.performUndo(of: batch)
        runAsync { await store.drainPendingPersists() }
        XCTAssertTrue(store.isStale, "A later failed write must not clear an already-confirmed stale state")
    }

    // CF-29 positive + batch-clock negative: undo still works within the same
    // session, and switching destinations clears batch-clock undo targets too.
    func testSameSessionUndoWorksAndBatchUndoIsClearedAcrossDestinations() throws {
        let destA = tempDir.appendingPathComponent("BatchDestA", isDirectory: true)
        let destB = tempDir.appendingPathComponent("BatchDestB", isDirectory: true)
        try FileManager.default.createDirectory(at: destA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destB, withIntermediateDirectories: true)

        var itemA = makeItem()
        itemA.dateSource = .photoMetadata
        itemA.dateConfidence = .high
        itemA.issues = []
        itemA.resolvedDate = Date(timeIntervalSince1970: 1_700_000_000)

        var itemB = itemA
        itemB.sourcePath = "/src/IMG_0009.HEIC"
        itemB.identityRawValue = "4096_feedface0011"

        let encoder = JSONEncoder()
        let artifactA = destA.appendingPathComponent("previewA.jsonl")
        let artifactB = destB.appendingPathComponent("previewB.jsonl")
        try String(data: encoder.encode(itemA), encoding: .utf8)!.write(to: artifactA, atomically: true, encoding: .utf8)
        try String(data: encoder.encode(itemB), encoding: .utf8)!.write(to: artifactB, atomically: true, encoding: .utf8)

        let store = PreviewReviewStore()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        store.undoManager = undoManager

        runAsync { await store.load(artifactPath: artifactA.path, destinationRoot: destA.path) }

        // Positive: same-session row edit + undo restores original state.
        undoManager.beginUndoGrouping()
        runAsync {
            await store.saveOverride(
                for: store.items[0],
                captureDate: Date(timeIntervalSince1970: 1_700_050_000),
                eventName: "SameSession"
            )
        }
        undoManager.endUndoGrouping()
        XCTAssertEqual(store.items[0].acceptedEventName, "SameSession")
        XCTAssertTrue(undoManager.canUndo)
        undoManager.undo()
        runAsync { await store.drainPendingPersists() }
        XCTAssertNil(store.items[0].acceptedEventName, "Same-session undo must still restore the prior item")

        // Apply a camera-clock batch in Destination A (registers BatchUndoTarget).
        let correction = BatchClockCorrection.shift(seconds: 3600)
        let batchPreview = BatchClockPlanner.preview(
            items: store.items,
            selection: BatchClockSelection(),
            correction: correction,
            partners: [:],
            context: BatchClockContext(sourceRoot: "/src", destinationRoot: destA.path, folderStructure: .yyyyMMDD)
        )
        undoManager.beginUndoGrouping()
        let applied = runAsync {
            await store.applyBatch(batchPreview, correction: correction)
        }
        undoManager.endUndoGrouping()
        XCTAssertNotNil(applied)
        XCTAssertTrue(undoManager.canUndo)

        // Switching to Destination B must clear the batch undo target too.
        runAsync { await store.load(artifactPath: artifactB.path, destinationRoot: destB.path) }
        XCTAssertFalse(undoManager.canUndo, "Batch-clock undo target must be cleared when switching destinations")
        runAsync { await store.drainPendingPersists() }
    }
}
