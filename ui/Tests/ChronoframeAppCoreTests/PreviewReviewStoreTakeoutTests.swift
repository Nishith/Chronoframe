import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// Choosing a Google Takeout date saves a path-scoped review override.
/// Undo brings the offer back.
/// Undo is driven through `applyRestore`, never `UndoManager` inside an async
/// test body (see `PreviewReviewUndoTests`).
@MainActor
final class PreviewReviewStoreTakeoutTests: XCTestCase {
    nonisolated(unsafe) private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PreviewReviewStoreTakeoutTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        tempDir = nil
        super.tearDown()
    }

    private final class Box<T> { var value: T? }

    @discardableResult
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

    // 2019-07-15 03:00 UTC: the UTC day is the 15th, the day in Los Angeles is the 14th.
    private let takeoutInstant = Date(timeIntervalSince1970: 1_563_160_800)

    private func makeConflictRow() -> PreviewReviewItem {
        PreviewReviewItem(
            sourcePath: "/src/IMG_0001.HEIC",
            identityRawValue: "1024_deadbeefcafe",
            resolvedDate: Date(timeIntervalSince1970: 1_000_000),
            dateSource: .fileSystemCreation,
            dateConfidence: .low,
            plannedDestinationPath: "/dst/1970/01/12/IMG_0001.HEIC",
            status: .ready,
            issues: [.conflictingDates],
            alternativeDate: DateReviewAlternative(date: takeoutInstant, source: .takeoutMetadata),
            bucketTimeZoneOffsetSeconds: 19_800
        )
    }

    private func makeNoDateRow() -> PreviewReviewItem {
        PreviewReviewItem(
            sourcePath: "/src/IMG_0002.HEIC",
            identityRawValue: "2048_feedfacecafe",
            resolvedDate: nil,
            dateSource: .unknown,
            dateConfidence: .unknown,
            plannedDestinationPath: nil,
            status: .ready,
            issues: [.unknownDate],
            alternativeDate: DateReviewAlternative(date: takeoutInstant, source: .takeoutMetadata)
        )
    }

    private func makeLoadedStore(_ item: PreviewReviewItem) throws -> PreviewReviewStore {
        let url = tempDir.appendingPathComponent("preview_review_test.jsonl")
        let line = String(data: try JSONEncoder().encode(item), encoding: .utf8) ?? ""
        try line.write(to: url, atomically: true, encoding: .utf8)
        let store = PreviewReviewStore()
        let root = tempDir.path
        runAsync { await store.load(artifactPath: url.path, destinationRoot: root) }
        XCTAssertEqual(store.items.count, 1)
        return store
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

    // AGENTS-INVARIANT: 38
    func testChoosingTheTakeoutAlternativeSavesAnOrdinaryOverrideAndBucketsByUTCDay() throws {
        let row = makeConflictRow()
        let store = try makeLoadedStore(row)
        let alternative = try XCTUnwrap(store.items[0].alternativeDate)
        XCTAssertEqual(alternative.source, .takeoutMetadata)

        runAsync {
            await store.saveOverride(
                for: store.items[0],
                captureDate: alternative.date,
                eventName: nil,
                actionName: "Use Alternative Date"
            )
        }
        runAsync { await store.drainPendingPersists() }

        // The row becomes a user override scoped to this path.
        XCTAssertEqual(store.items[0].resolvedDate, takeoutInstant)
        XCTAssertEqual(store.items[0].dateSource, .userOverride)
        XCTAssertEqual(store.items[0].dateConfidence, .high)
        XCTAssertNil(store.items[0].alternativeDate)
        XCTAssertNil(store.items[0].bucketTimeZoneOffsetSeconds)
        XCTAssertFalse(store.items[0].issues.contains(.conflictingDates))
        XCTAssertNil(store.errorMessage)

        // The saved date is scoped to this item, including after a reload.
        let saved = try XCTUnwrap(savedOverride(for: row))
        XCTAssertEqual(saved.captureDate, takeoutInstant)
        XCTAssertTrue(saved.dateIsItemSpecific)
        XCTAssertTrue(store.items[0].dateIsItemSpecific == true)
        XCTAssertFalse(saved.dateConflictAccepted)

        // The folder is the UTC day, not the day in the Mac's zone.
        XCTAssertEqual(DateClassification.bucket(for: saved.captureDate), "2019-07-15")
    }

    func testChoosingItOnANoDateRowClearsTheUnknownDateFlag() throws {
        let row = makeNoDateRow()
        let store = try makeLoadedStore(row)
        store.filter = .unknownDate
        XCTAssertEqual(store.filteredItems.map(\.sourcePath), [row.sourcePath])

        runAsync {
            await store.saveOverride(
                for: store.items[0],
                captureDate: try! XCTUnwrap(store.items[0].alternativeDate?.date),
                eventName: nil,
                actionName: "Use Alternative Date"
            )
        }
        runAsync { await store.drainPendingPersists() }

        XCTAssertEqual(store.items[0].resolvedDate, takeoutInstant)
        XCTAssertEqual(store.items[0].dateSource, .userOverride)
        XCTAssertFalse(store.items[0].issues.contains(.unknownDate))
        XCTAssertNil(store.items[0].alternativeDate)
        XCTAssertFalse(store.items[0].needsAttention)
        XCTAssertTrue(store.filteredItems.isEmpty)
        XCTAssertEqual(try savedOverride(for: row)?.captureDate, takeoutInstant)
    }

    func testUndoRestoresTheTakeoutOffer() throws {
        for row in [makeConflictRow(), makeNoDateRow()] {
            let store = try makeLoadedStore(row)
            let before = store.items[0]
            let instant = takeoutInstant
            runAsync {
                await store.saveOverride(
                    for: store.items[0],
                    captureDate: instant,
                    eventName: nil,
                    actionName: "Use Alternative Date"
                )
            }
            let chosen = store.items[0]
            XCTAssertNotEqual(chosen, before)

            // Undo: the whole-item snapshot comes back, offer and flags included.
            store.applyRestore(before, actionName: "Use Alternative Date")
            XCTAssertEqual(store.items[0], before)
            XCTAssertEqual(store.items[0].alternativeDate?.source, .takeoutMetadata)
            XCTAssertEqual(store.items[0].alternativeDate?.date, takeoutInstant)
            XCTAssertTrue(store.items[0].needsAttention)
            runAsync { await store.drainPendingPersists() }
            XCTAssertNil(try savedOverride(for: row))

            // Redo brings the chosen date back.
            store.applyRestore(chosen, actionName: "Use Alternative Date")
            XCTAssertEqual(store.items[0], chosen)
            runAsync { await store.drainPendingPersists() }
            XCTAssertEqual(try savedOverride(for: row)?.captureDate, takeoutInstant)
            XCTAssertTrue(try savedOverride(for: row)?.dateIsItemSpecific == true)
        }
    }

    func testKeepingTheDateRecordsWhichOfferItAnswered() throws {
        let row = makeConflictRow()
        let store = try makeLoadedStore(row)

        runAsync { await store.keepCurrentDate(for: store.items[0]) }
        runAsync { await store.drainPendingPersists() }

        XCTAssertEqual(store.items[0].dateConflictAccepted, true)
        XCTAssertEqual(store.items[0].dateConflictAcceptedSource, .takeoutMetadata)
        XCTAssertNil(store.items[0].alternativeDate)
        let saved = try XCTUnwrap(savedOverride(for: row))
        XCTAssertTrue(saved.dateConflictAccepted)
        XCTAssertEqual(saved.dateConflictAcceptedSource, .takeoutMetadata)

        // Naming an event afterwards keeps the decision and what it answered.
        runAsync { await store.saveOverride(for: store.items[0], captureDate: nil, eventName: "Trip") }
        runAsync { await store.drainPendingPersists() }
        XCTAssertEqual(try savedOverride(for: row)?.dateConflictAcceptedSource, .takeoutMetadata)
        XCTAssertEqual(store.items[0].dateConflictAcceptedSource, .takeoutMetadata)

        // Choosing a date replaces the decision.
        let instant = takeoutInstant
        runAsync { await store.saveOverride(for: store.items[0], captureDate: instant, eventName: nil) }
        runAsync { await store.drainPendingPersists() }
        XCTAssertNil(store.items[0].dateConflictAcceptedSource)
        XCTAssertNil(try savedOverride(for: row)?.dateConflictAcceptedSource)
    }
}
