import Foundation
import XCTest
@testable import ChronoframeCore

/// WP-03 of the batch-clock plan: the pure batch engine. Every test works on
/// hand-built `PreviewReviewItem` values; no file is read.
final class ChronoframeCoreBatchClockPlannerTests: XCTestCase {
    private let context = BatchClockContext(
        sourceRoot: "/src",
        destinationRoot: "/dest",
        folderStructure: .yyyyMMDD
    )

    // MARK: - Shift

    func testShiftMovesEveryItemByTheSameOffsetAndKeepsRelativeTimes() throws {
        let first = utc(2024, 6, 14, 9, 0, 0)
        let second = utc(2024, 6, 14, 9, 45, 30)
        let third = utc(2024, 6, 15, 18, 5, 0)
        let items = [
            item("/src/Trip/a.jpg", date: first),
            item("/src/Trip/b.jpg", date: second),
            item("/src/Trip/c.jpg", date: third),
        ]
        let shift = 3 * 3_600 + 12 * 60

        let preview = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(),
            correction: .shift(seconds: shift),
            partners: [:],
            context: context
        )

        XCTAssertEqual(preview.rows.map(\.sourcePath), items.map(\.sourcePath))
        let newDates = try preview.rows.map { try XCTUnwrap($0.newDate) }
        XCTAssertEqual(newDates[0], first.addingTimeInterval(TimeInterval(shift)))
        XCTAssertEqual(newDates[1].timeIntervalSince(newDates[0]), second.timeIntervalSince(first))
        XCTAssertEqual(newDates[2].timeIntervalSince(newDates[1]), third.timeIntervalSince(second))
        XCTAssertEqual(preview.rows.map(\.oldDate), [first, second, third])
        XCTAssertEqual(preview.rows.map(\.outcome), [.changes, .changes, .changes])
        XCTAssertEqual(preview.changeCount, 3)

        let earlier = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(),
            correction: .shift(seconds: -3_600),
            partners: [:],
            context: context
        )
        XCTAssertEqual(earlier.rows.first?.newDate, first.addingTimeInterval(-3_600))
    }

    func testShiftKeepsEachItemsOwnTimeZoneOffset() throws {
        let instant = utc(2024, 6, 14, 12, 0, 0)
        let items = [
            item("/src/a.jpg", date: instant, offset: 5 * 3_600),
            item("/src/b.jpg", date: instant, offset: nil),
            item("/src/c.jpg", date: instant, offset: -8 * 3_600),
        ]

        let preview = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(),
            correction: .shift(seconds: 600),
            partners: [:],
            context: context
        )

        XCTAssertEqual(preview.rows.map(\.bucketTimeZoneOffsetSeconds), [5 * 3_600, nil, -8 * 3_600])
        // A date without an offset is written with an explicit 0 (both file by the UTC day).
        XCTAssertEqual(preview.entries.map(\.bucketTimeZoneOffsetSeconds), [5 * 3_600, 0, -8 * 3_600])
    }

    func testShiftAcrossLocalMidnightMovesTheFolderByLocalDay() throws {
        // 18:00 UTC on 14 June is 23:00 on 14 June at +05:00; two hours later is 01:00 on 15 June there.
        let instant = utc(2024, 6, 14, 18, 0, 0)
        let local = item("/src/local.jpg", date: instant, offset: 5 * 3_600)
        // The same instant without an offset still files under its UTC day after the same shift.
        let plain = item("/src/plain.jpg", date: instant, offset: nil)

        let preview = BatchClockPlanner.preview(
            items: [local, plain],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 2 * 3_600),
            partners: [:],
            context: context
        )

        let localRow = try XCTUnwrap(preview.rows.first { $0.sourcePath == local.sourcePath })
        XCTAssertEqual(localRow.oldDayBucket, "2024-06-14")
        XCTAssertEqual(localRow.newDayBucket, "2024-06-15")
        XCTAssertEqual(localRow.oldFolder, "/dest/2024/06/14")
        XCTAssertEqual(localRow.newFolder, "/dest/2024/06/15")
        XCTAssertTrue(localRow.movesToAnotherFolder)

        let plainRow = try XCTUnwrap(preview.rows.first { $0.sourcePath == plain.sourcePath })
        XCTAssertEqual(plainRow.oldDayBucket, "2024-06-14")
        XCTAssertEqual(plainRow.newDayBucket, "2024-06-14")
        XCTAssertFalse(plainRow.movesToAnotherFolder)
        XCTAssertEqual(preview.movingCount, 1)
        XCTAssertEqual(preview.changeCount, 2)
    }

    func testShiftSkipsAnItemWithoutADate() throws {
        let undated = item("/src/undated.jpg", date: nil)
        let dated = item("/src/dated.jpg", date: utc(2024, 6, 14, 9, 0, 0))

        let preview = BatchClockPlanner.preview(
            items: [undated, dated],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )

        let row = try XCTUnwrap(preview.rows.first { $0.sourcePath == undated.sourcePath })
        XCTAssertEqual(row.outcome, .skipped(.noDate))
        XCTAssertNil(row.oldDate)
        XCTAssertNil(row.newDate)
        XCTAssertFalse(row.movesToAnotherFolder)
        XCTAssertEqual(preview.entries.map(\.sourcePath), [dated.sourcePath])
        XCTAssertEqual(preview.skippedCount(.noDate), 1)
        XCTAssertEqual(preview.skippedCount, 1)
    }

    // MARK: - Set date

    func testAssignDayKeepsTheTimeOfDayInTheItemsZone() throws {
        // 21:30:15 UTC on 14 June is 02:30:15 on 15 June at +05:00.
        let withOffset = item("/src/offset.jpg", date: utc(2024, 6, 14, 21, 30, 15), offset: 5 * 3_600)
        let withoutOffset = item("/src/plain.jpg", date: utc(2024, 6, 14, 21, 30, 15), offset: nil)

        let preview = BatchClockPlanner.preview(
            items: [withOffset, withoutOffset],
            selection: BatchClockSelection(),
            correction: .assignDay(year: 2024, month: 7, day: 4),
            partners: [:],
            context: context
        )

        let offsetRow = try XCTUnwrap(preview.rows.first { $0.sourcePath == withOffset.sourcePath })
        // 02:30:15 on 4 July at +05:00 is 21:30:15 UTC on 3 July.
        XCTAssertEqual(offsetRow.newDate, utc(2024, 7, 3, 21, 30, 15))
        XCTAssertEqual(offsetRow.newDayBucket, "2024-07-04")
        XCTAssertEqual(offsetRow.bucketTimeZoneOffsetSeconds, 5 * 3_600)
        XCTAssertEqual(offsetRow.newFolder, "/dest/2024/07/04")

        let plainRow = try XCTUnwrap(preview.rows.first { $0.sourcePath == withoutOffset.sourcePath })
        XCTAssertEqual(plainRow.newDate, utc(2024, 7, 4, 21, 30, 15))
        XCTAssertEqual(plainRow.newDayBucket, "2024-07-04")
        XCTAssertNil(plainRow.bucketTimeZoneOffsetSeconds)
    }

    func testAssignDayGivesAnUndatedItemNoonUTC() throws {
        let undated = item("/src/undated.jpg", date: nil)

        let preview = BatchClockPlanner.preview(
            items: [undated],
            selection: BatchClockSelection(),
            correction: .assignDay(year: 2024, month: 7, day: 4),
            partners: [:],
            context: context
        )

        let row = try XCTUnwrap(preview.rows.first)
        XCTAssertEqual(row.outcome, .changes)
        XCTAssertNil(row.oldDate)
        XCTAssertEqual(row.newDate, utc(2024, 7, 4, 12, 0, 0))
        XCTAssertNil(row.bucketTimeZoneOffsetSeconds)
        XCTAssertEqual(row.oldDayBucket, "Unknown_Date")
        XCTAssertEqual(row.oldFolder, "/dest/Unknown_Date")
        XCTAssertEqual(row.newDayBucket, "2024-07-04")
        XCTAssertEqual(row.newFolder, "/dest/2024/07/04")
        XCTAssertTrue(row.movesToAnotherFolder)
        XCTAssertEqual(preview.entries.count, 1)
    }

    // MARK: - Eligibility

    func testAlreadyThereItemsAreListedAsSkipped() throws {
        let there = item("/src/there.jpg", date: utc(2024, 6, 14, 9, 0, 0), status: .alreadyInDestination)

        let preview = BatchClockPlanner.preview(
            items: [there],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 3_600),
            partners: [:],
            context: context
        )

        let row = try XCTUnwrap(preview.rows.first)
        XCTAssertEqual(row.outcome, .skipped(.alreadyInLibrary))
        XCTAssertEqual(row.status, .alreadyInDestination)
        XCTAssertNil(row.newDate)
        XCTAssertNil(row.newFolder)
        XCTAssertFalse(row.movesToAnotherFolder)
        XCTAssertTrue(preview.entries.isEmpty)
        XCTAssertEqual(preview.skippedCount(.alreadyInLibrary), 1)
    }

    func testUnreadableItemsAreListedAsSkipped() throws {
        let hashError = item("/src/hash.jpg", date: utc(2024, 6, 14, 9, 0, 0), status: .hashError, identity: .some(nil))
        let noIdentity = item("/src/noidentity.jpg", date: utc(2024, 6, 14, 9, 0, 0), status: .ready, identity: .some(nil))
        let badIdentity = item(
            "/src/bad.jpg",
            date: utc(2024, 6, 14, 9, 0, 0),
            status: .ready,
            identity: .some("not-an-identity")
        )

        let preview = BatchClockPlanner.preview(
            items: [hashError, noIdentity, badIdentity],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 3_600),
            partners: [:],
            context: context
        )

        XCTAssertEqual(preview.rows.count, 3)
        for row in preview.rows {
            XCTAssertEqual(row.outcome, .skipped(.unreadable), row.sourcePath)
            XCTAssertNil(row.identity)
            XCTAssertNil(row.newDate)
        }
        XCTAssertEqual(preview.skippedCount(.unreadable), 3)
        XCTAssertTrue(preview.entries.isEmpty)
    }

    func testExactCopyIsShiftedAndItsFolderIsInTheDuplicateDirectory() throws {
        let copy = item("/src/copy.jpg", date: utc(2024, 6, 14, 20, 0, 0), status: .duplicate)

        let preview = BatchClockPlanner.preview(
            items: [copy],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 5 * 3_600),
            partners: [:],
            context: context
        )

        let row = try XCTUnwrap(preview.rows.first)
        XCTAssertEqual(row.outcome, .changes)
        XCTAssertEqual(row.oldFolder, "/dest/Duplicate/2024/06/14")
        XCTAssertEqual(row.newFolder, "/dest/Duplicate/2024/06/15")
        XCTAssertTrue(row.movesToAnotherFolder)
        XCTAssertEqual(preview.entries.count, 1)
    }

    func testResultOutsideValidYearsIsSkipped() throws {
        let late = item("/src/late.jpg", date: utc(2100, 12, 30, 12, 0, 0))
        let early = item("/src/early.jpg", date: utc(1900, 1, 5, 12, 0, 0))
        let fine = item("/src/fine.jpg", date: utc(2100, 12, 30, 12, 0, 0))

        let forward = BatchClockPlanner.preview(
            items: [late, fine],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 10 * 86_400),
            partners: [:],
            context: context
        )
        XCTAssertEqual(forward.rows.map(\.outcome), [.skipped(.outOfRange), .skipped(.outOfRange)])
        XCTAssertEqual(forward.rows.compactMap(\.newDate), [])
        XCTAssertTrue(forward.entries.isEmpty)

        let backward = BatchClockPlanner.preview(
            items: [early],
            selection: BatchClockSelection(),
            correction: .shift(seconds: -10 * 86_400),
            partners: [:],
            context: context
        )
        XCTAssertEqual(backward.rows.map(\.outcome), [.skipped(.outOfRange)])
        XCTAssertEqual(backward.skippedCount(.outOfRange), 1)

        // The last valid day is still allowed.
        let boundary = BatchClockPlanner.preview(
            items: [fine],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 86_400),
            partners: [:],
            context: context
        )
        XCTAssertEqual(boundary.rows.map(\.outcome), [.changes])
        XCTAssertEqual(boundary.rows.first?.newDayBucket, "2100-12-31")
    }

    func testUnchangedDateIsListedAndNotWritten() throws {
        let instant = utc(2024, 6, 14, 9, 0, 0)
        let items = [item("/src/a.jpg", date: instant), item("/src/b.jpg", date: instant, offset: 3_600)]

        let zeroShift = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(),
            correction: .shift(seconds: 0),
            partners: [:],
            context: context
        )
        XCTAssertEqual(zeroShift.rows.map(\.outcome), [.unchanged, .unchanged])
        XCTAssertEqual(zeroShift.rows.map(\.newDate), [instant, instant])
        XCTAssertEqual(zeroShift.rows.map(\.oldFolder), zeroShift.rows.map(\.newFolder))
        XCTAssertTrue(zeroShift.entries.isEmpty)
        XCTAssertEqual(zeroShift.changeCount, 0)
        XCTAssertEqual(zeroShift.movingCount, 0)

        // Assigning the day an item already has keeps its time of day, so nothing changes.
        let sameDay = BatchClockPlanner.preview(
            items: [items[0]],
            selection: BatchClockSelection(),
            correction: .assignDay(year: 2024, month: 6, day: 14),
            partners: [:],
            context: context
        )
        XCTAssertEqual(sameDay.rows.map(\.outcome), [.unchanged])
        XCTAssertTrue(sameDay.entries.isEmpty)
    }

    // MARK: - Selection

    func testSelectionByFolderIncludesSubfolders() throws {
        let items = [
            item("/src/Trip/a.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
            item("/src/Trip/Day1/b.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
            item("/src/Trip/Day1/Deep/c.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
            item("/src/TripExtra/d.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
            item("/src/Other/e.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
            item("/src/root.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
        ]

        let trip = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(folders: ["/src/Trip"]),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )
        XCTAssertEqual(
            trip.rows.map(\.sourcePath),
            ["/src/Trip/Day1/Deep/c.jpg", "/src/Trip/Day1/b.jpg", "/src/Trip/a.jpg"].sorted()
        )

        let two = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(folders: ["/src/Trip/Day1", "/src/Other"]),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )
        XCTAssertEqual(
            Set(two.rows.map(\.sourcePath)),
            ["/src/Trip/Day1/b.jpg", "/src/Trip/Day1/Deep/c.jpg", "/src/Other/e.jpg"]
        )

        // A trailing slash on a chosen folder does not change what it matches.
        let slash = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(folders: ["/src/Trip/"]),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )
        XCTAssertEqual(slash.rows.count, 3)
    }

    // AGENTS-INVARIANT: 36
    func testFolderChoicesListEachChosenFolderAndItsSubfolders() throws {
        // Several chosen folders are staged, so the source root is the staging folder.
        let items = [
            item("/one/A/a.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
            item("/one/A/Day1/b.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
            item("/two/B/c.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
            item("/loose/d.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
        ]

        let choices = BatchClockPlanner.choices(
            forFoldersIn: items,
            sourceRoot: "/caches/drop-1",
            chosenFolders: ["/one/A", "/two/B", "/loose/d.jpg"]
        )

        XCTAssertEqual(choices.map(\.id), ["/one/A", "/one/A/Day1", "/two/B"])
        XCTAssertEqual(choices.map(\.title), ["A", "A/Day1", "B"])
        XCTAssertEqual(choices.map(\.itemCount), [2, 1, 1])

        let preview = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(folders: ["/one/A"]),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )
        XCTAssertEqual(preview.rows.map(\.sourcePath), ["/one/A/Day1/b.jpg", "/one/A/a.jpg"])
    }

    func testChosenFoldersWithTheSameNameAreToldApart() {
        let items = [
            item("/cards/one/DCIM/a.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
            item("/cards/two/DCIM/100/b.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
        ]

        let choices = BatchClockPlanner.choices(
            forFoldersIn: items,
            sourceRoot: "/caches/drop-1",
            chosenFolders: ["/cards/one/DCIM", "/cards/two/DCIM"]
        )

        XCTAssertEqual(choices.map(\.title), ["one/DCIM", "two/DCIM", "two/DCIM/100"])
    }

    func testFolderChoicesOfOneSourceFolderListOnlyItsSubfolders() {
        let items = [
            item("/src/root.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
            item("/src/Trip/a.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
            item("/src/Trip/Day1/b.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
        ]

        let choices = BatchClockPlanner.choices(forFoldersIn: items, sourceRoot: "/src/")

        XCTAssertEqual(choices.map(\.id), ["/src/Trip", "/src/Trip/Day1"])
        XCTAssertEqual(choices.map(\.title), ["Trip", "Trip/Day1"])
        XCTAssertEqual(choices.map(\.itemCount), [2, 1])
    }

    func testFolderChoicesIgnoreRootOrEmptyChosenFoldersWithoutLooping() {
        let items = [
            item("/src/Trip/a.jpg", date: utc(2024, 6, 14, 9, 0, 0)),
        ]
        let choices = BatchClockPlanner.choices(
            forFoldersIn: items,
            sourceRoot: "/src",
            chosenFolders: ["/", ""]
        )
        XCTAssertEqual(choices.map(\.title), ["Trip"])
    }

    func testSelectionByCameraAndByUnknownCamera() throws {
        let items = [
            item("/src/a.jpg", date: utc(2024, 6, 14, 9, 0, 0), camera: "Canon EOS R5"),
            item("/src/b.jpg", date: utc(2024, 6, 14, 9, 0, 0), camera: "Apple iPhone 15"),
            item("/src/c.jpg", date: utc(2024, 6, 14, 9, 0, 0), camera: nil),
            item("/src/d.mov", date: utc(2024, 6, 14, 9, 0, 0), camera: ""),
        ]

        let canon = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(cameraModels: ["Canon EOS R5"]),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )
        XCTAssertEqual(canon.rows.map(\.sourcePath), ["/src/a.jpg"])

        let unknown = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(cameraModels: [BatchClockSelection.unknownCamera]),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )
        XCTAssertEqual(unknown.rows.map(\.sourcePath), ["/src/c.jpg", "/src/d.mov"])

        let either = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(cameraModels: ["Apple iPhone 15", BatchClockSelection.unknownCamera]),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )
        XCTAssertEqual(either.rows.map(\.sourcePath), ["/src/b.jpg", "/src/c.jpg", "/src/d.mov"])
    }

    func testSelectionByDayRangeUsesTheFolderDayAndIsInclusive() throws {
        let items = [
            // 21:00 UTC on 14 June is 02:00 on 15 June at +05:00: it files under the 15th.
            item("/src/local15.jpg", date: utc(2024, 6, 14, 21, 0, 0), offset: 5 * 3_600),
            item("/src/utc15.jpg", date: utc(2024, 6, 15, 23, 59, 59)),
            item("/src/utc16.jpg", date: utc(2024, 6, 16, 0, 0, 0)),
            item("/src/utc14.jpg", date: utc(2024, 6, 14, 23, 59, 59)),
            item("/src/undated.jpg", date: nil),
        ]

        let single = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(firstDay: "2024-06-15", lastDay: "2024-06-15"),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )
        XCTAssertEqual(single.rows.map(\.sourcePath), ["/src/local15.jpg", "/src/utc15.jpg"])

        let openEnd = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(firstDay: "2024-06-15"),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )
        XCTAssertEqual(openEnd.rows.map(\.sourcePath), ["/src/local15.jpg", "/src/utc15.jpg", "/src/utc16.jpg"])

        let openStart = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(lastDay: "2024-06-14"),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )
        XCTAssertEqual(openStart.rows.map(\.sourcePath), ["/src/utc14.jpg"])
        XCTAssertFalse(openStart.rows.contains { $0.sourcePath == "/src/undated.jpg" })
    }

    func testSelectionKindsCombineWithAnd() throws {
        let day = utc(2024, 6, 14, 9, 0, 0)
        let items = [
            item("/src/Trip/a.jpg", date: day, camera: "Canon"),
            item("/src/Trip/b.jpg", date: day, camera: "Apple"),
            item("/src/Other/c.jpg", date: day, camera: "Canon"),
            item("/src/Trip/d.jpg", date: utc(2024, 6, 20, 9, 0, 0), camera: "Canon"),
        ]

        let preview = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(
                folders: ["/src/Trip"],
                cameraModels: ["Canon"],
                firstDay: "2024-06-14",
                lastDay: "2024-06-14"
            ),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )

        XCTAssertEqual(preview.rows.map(\.sourcePath), ["/src/Trip/a.jpg"])
        XCTAssertEqual(preview.selectedCount, 1)
    }

    func testEmptySelectionSelectsEveryItem() throws {
        let items = [
            item("/src/a.jpg", date: utc(2024, 6, 14, 9, 0, 0), camera: "Canon"),
            item("/src/b.jpg", date: nil),
            item("/src/c.jpg", date: utc(2024, 6, 14, 9, 0, 0), status: .alreadyInDestination),
        ]

        XCTAssertTrue(BatchClockSelection().isEmpty)
        XCTAssertFalse(BatchClockSelection(folders: ["/src"]).isEmpty)
        XCTAssertFalse(BatchClockSelection(cameraModels: [BatchClockSelection.unknownCamera]).isEmpty)
        XCTAssertFalse(BatchClockSelection(firstDay: "2024-06-14").isEmpty)
        XCTAssertFalse(BatchClockSelection(lastDay: "2024-06-14").isEmpty)

        let preview = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )
        XCTAssertEqual(preview.rows.count, 3)
        XCTAssertEqual(preview.selectedCount, 3)
        XCTAssertEqual(preview.partnerCount, 0)
    }

    // MARK: - Partners

    func testPartnerJoinsTheBatchAndIsLabelled() throws {
        let jpeg = item("/src/Trip/IMG_1.JPG", date: utc(2024, 6, 14, 9, 0, 0), camera: "Canon")
        // The RAW has no camera model, so the camera filter alone would not select it.
        let raw = item("/src/Trip/IMG_1.CR2", date: utc(2024, 6, 14, 9, 0, 1), camera: nil)
        let other = item("/src/Trip/IMG_2.JPG", date: utc(2024, 6, 14, 9, 0, 0), camera: "Phone")

        let preview = BatchClockPlanner.preview(
            items: [jpeg, raw, other],
            selection: BatchClockSelection(cameraModels: ["Canon"]),
            correction: .shift(seconds: 3_600),
            partners: [jpeg.sourcePath: [raw.sourcePath], raw.sourcePath: [jpeg.sourcePath]],
            context: context
        )

        XCTAssertEqual(preview.rows.map(\.sourcePath), [raw.sourcePath, jpeg.sourcePath])
        let rawRow = try XCTUnwrap(preview.rows.first { $0.sourcePath == raw.sourcePath })
        let jpegRow = try XCTUnwrap(preview.rows.first { $0.sourcePath == jpeg.sourcePath })
        XCTAssertEqual(rawRow.pairedWith, jpeg.sourcePath)
        XCTAssertNil(jpegRow.pairedWith)
        XCTAssertEqual(rawRow.fileName, "IMG_1.CR2")
        XCTAssertEqual(rawRow.outcome, .changes)
        XCTAssertEqual(rawRow.newDate, utc(2024, 6, 14, 10, 0, 1))
        XCTAssertEqual(preview.selectedCount, 1)
        XCTAssertEqual(preview.partnerCount, 1)
        XCTAssertEqual(preview.changeCount, 2)

        // A partner that is itself skipped is still listed, with its reason.
        let there = item("/src/Trip/IMG_3.CR2", date: utc(2024, 6, 14, 9, 0, 0), status: .alreadyInDestination)
        let cooked = item("/src/Trip/IMG_3.JPG", date: utc(2024, 6, 14, 9, 0, 0), camera: "Canon")
        let skippedPartner = BatchClockPlanner.preview(
            items: [there, cooked],
            selection: BatchClockSelection(cameraModels: ["Canon"]),
            correction: .shift(seconds: 3_600),
            partners: [cooked.sourcePath: [there.sourcePath]],
            context: context
        )
        let thereRow = try XCTUnwrap(skippedPartner.rows.first { $0.sourcePath == there.sourcePath })
        XCTAssertEqual(thereRow.pairedWith, cooked.sourcePath)
        XCTAssertEqual(thereRow.outcome, .skipped(.alreadyInLibrary))
        // ...and the selected half stays with it.
        let cookedRow = try XCTUnwrap(skippedPartner.rows.first { $0.sourcePath == cooked.sourcePath })
        XCTAssertEqual(cookedRow.outcome, .skipped(.partnerBlocks))
        XCTAssertTrue(skippedPartner.entries.isEmpty)
    }

    func testAWrittenDateAlwaysCarriesAnExplicitOffset() throws {
        // No offset buckets by the UTC day; the entry says 0 so every view reads the date in UTC.
        let plain = item("/src/Trip/IMG_1.JPG", date: utc(2024, 6, 14, 23, 30, 0))
        let zoned = item("/src/Trip/IMG_2.JPG", date: utc(2024, 6, 14, 23, 30, 0), offset: 32_400)

        let preview = BatchClockPlanner.preview(
            items: [plain, zoned],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 3_600),
            partners: [:],
            context: context
        )

        let offsets = Dictionary(uniqueKeysWithValues: preview.entries.map { ($0.sourcePath, $0.bucketTimeZoneOffsetSeconds) })
        XCTAssertEqual(offsets[plain.sourcePath], 0)
        XCTAssertEqual(offsets[zoned.sourcePath], 32_400)
        // The folder is the same either way: nil and 0 both file by the UTC day.
        let plainRow = try XCTUnwrap(preview.rows.first { $0.sourcePath == plain.sourcePath })
        XCTAssertNil(plainRow.bucketTimeZoneOffsetSeconds)
        XCTAssertEqual(
            DateClassification.bucket(for: plainRow.newDate, timeZoneOffsetSeconds: 0),
            plainRow.newDayBucket
        )
    }

    // AGENTS-INVARIANT: 36
    func testAPairWhoseOtherHalfCannotChangeIsLeftAsItIs() throws {
        // Shift: the RAW has a date, its JPEG has none. Moving only the RAW would split the pair.
        let raw = item("/src/Trip/IMG_1.CR2", date: utc(2024, 6, 14, 9, 0, 0), identity: "10_raw")
        let jpeg = item("/src/Trip/IMG_1.JPG", date: nil)
        // An identical copy of the RAW elsewhere would follow the RAW's row, so it is held back too.
        let rawCopy = item("/src/Backup/IMG_1.CR2", date: utc(2024, 6, 14, 9, 0, 0), identity: "10_raw")
        let unrelated = item("/src/Trip/IMG_2.JPG", date: utc(2024, 6, 14, 9, 0, 0))

        let preview = BatchClockPlanner.preview(
            items: [raw, jpeg, rawCopy, unrelated],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 86_400),
            partners: [raw.sourcePath: [jpeg.sourcePath], jpeg.sourcePath: [raw.sourcePath]],
            context: context
        )

        let outcomes = Dictionary(uniqueKeysWithValues: preview.rows.map { ($0.sourcePath, $0.outcome) })
        XCTAssertEqual(outcomes[jpeg.sourcePath], .skipped(.noDate))
        XCTAssertEqual(outcomes[raw.sourcePath], .skipped(.identicalCopyBlocks))
        XCTAssertEqual(outcomes[rawCopy.sourcePath], .skipped(.identicalCopyBlocks))
        XCTAssertEqual(outcomes[unrelated.sourcePath], .changes)
        XCTAssertEqual(preview.entries.map(\.sourcePath), [unrelated.sourcePath])
        for row in preview.rows where row.sourcePath != unrelated.sourcePath {
            XCTAssertNil(row.newFolder, row.sourcePath)
        }

        // Without the copy, the RAW carries the pair reason.
        let pairOnly = BatchClockPlanner.preview(
            items: [raw, jpeg],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 86_400),
            partners: [raw.sourcePath: [jpeg.sourcePath], jpeg.sourcePath: [raw.sourcePath]],
            context: context
        )
        XCTAssertEqual(pairOnly.rows.first { $0.sourcePath == raw.sourcePath }?.outcome, .skipped(.partnerBlocks))
        XCTAssertTrue(pairOnly.entries.isEmpty)
    }

    func testPartnerOutsideThePreviewIsIgnored() throws {
        let jpeg = item("/src/Trip/IMG_1.JPG", date: utc(2024, 6, 14, 9, 0, 0))

        let preview = BatchClockPlanner.preview(
            items: [jpeg],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 60),
            partners: [jpeg.sourcePath: ["/src/Trip/IMG_1.CR2", "/elsewhere/IMG_1.MOV"]],
            context: context
        )

        XCTAssertEqual(preview.rows.map(\.sourcePath), [jpeg.sourcePath])
        XCTAssertEqual(preview.partnerCount, 0)
    }

    func testPartnerIsNeverListedTwice() throws {
        let jpeg = item("/src/Trip/IMG_1.JPG", date: utc(2024, 6, 14, 9, 0, 0), camera: "Canon")
        let raw = item("/src/Trip/IMG_1.CR2", date: utc(2024, 6, 14, 9, 0, 0), camera: "Canon")
        let heic = item("/src/Trip/IMG_2.HEIC", date: utc(2024, 6, 14, 9, 0, 0), camera: "Canon")
        let mov = item("/src/Trip/IMG_2.MOV", date: utc(2024, 6, 14, 9, 0, 0), camera: nil)
        let map = [
            jpeg.sourcePath: [raw.sourcePath],
            raw.sourcePath: [jpeg.sourcePath],
            heic.sourcePath: [mov.sourcePath, mov.sourcePath],
            mov.sourcePath: [heic.sourcePath],
        ]

        // Both halves of the RAW pair are selected directly: each wins over its partner entry.
        let preview = BatchClockPlanner.preview(
            items: [jpeg, raw, heic, mov],
            selection: BatchClockSelection(cameraModels: ["Canon"]),
            correction: .shift(seconds: 60),
            partners: map,
            context: context
        )

        XCTAssertEqual(preview.rows.count, 4)
        XCTAssertEqual(Set(preview.rows.map(\.sourcePath)).count, 4)
        let byPath = Dictionary(uniqueKeysWithValues: preview.rows.map { ($0.sourcePath, $0) })
        XCTAssertNil(byPath[jpeg.sourcePath]?.pairedWith)
        XCTAssertNil(byPath[raw.sourcePath]?.pairedWith)
        XCTAssertNil(byPath[heic.sourcePath]?.pairedWith)
        XCTAssertEqual(byPath[mov.sourcePath]?.pairedWith, heic.sourcePath)
        XCTAssertEqual(preview.selectedCount, 3)
        XCTAssertEqual(preview.partnerCount, 1)
        XCTAssertEqual(preview.entries.count, 4)
    }

    // MARK: - Exact twins

    func testSelectingOneExactTwinListsTheOtherTwinAsAPartner() throws {
        let day = utc(2024, 6, 14, 20, 0, 0)
        let selected = item("/src/Trip/a.jpg", date: day, identity: .some("10_same"), camera: "Canon")
        // The twin is another copy of the same bytes: a different folder, no camera model, set aside as an exact copy.
        let twin = item("/src/Other/a.jpg", date: day, status: .duplicate, identity: .some("10_same"))
        let unrelated = item("/src/Trip/z.jpg", date: day, identity: .some("10_other"), camera: "Phone")

        let preview = BatchClockPlanner.preview(
            items: [selected, twin, unrelated],
            selection: BatchClockSelection(cameraModels: ["Canon"]),
            correction: .shift(seconds: 5 * 3_600),
            partners: [:],
            context: context
        )

        XCTAssertEqual(preview.rows.map(\.sourcePath), [twin.sourcePath, selected.sourcePath])
        let byPath = Dictionary(uniqueKeysWithValues: preview.rows.map { ($0.sourcePath, $0) })
        XCTAssertNil(byPath[selected.sourcePath]?.pairedWith)
        XCTAssertEqual(byPath[twin.sourcePath]?.pairedWith, selected.sourcePath)
        XCTAssertEqual(byPath[twin.sourcePath]?.outcome, .changes)
        XCTAssertEqual(byPath[twin.sourcePath]?.newFolder, "/dest/Duplicate/2024/06/15")
        XCTAssertEqual(preview.selectedCount, 1)
        XCTAssertEqual(preview.partnerCount, 1)
        XCTAssertEqual(preview.entries.map(\.sourcePath), [twin.sourcePath, selected.sourcePath])

        // Selecting both twins directly lists each once, and the selection wins over the twin entry.
        let both = BatchClockPlanner.preview(
            items: [selected, twin],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )
        XCTAssertEqual(both.rows.count, 2)
        XCTAssertEqual(both.rows.map(\.pairedWith), [nil, nil])
        XCTAssertEqual(both.partnerCount, 0)
    }

    // AGENTS-INVARIANT: 36
    func testATwinsOwnPartnerJoinsTheBatchSoThePairIsNotSplit() throws {
        let day = utc(2024, 6, 14, 20, 0, 0)
        let lone = item("/src/JPEGs/a.jpg", date: day, identity: .some("10_same"))
        let twin = item("/src/Card/a.jpg", date: day, identity: .some("10_same"))
        let cardRaw = item("/src/Card/a.raw", date: day, identity: .some("10_raw"))
        let cardRawTwin = item("/src/Backup/a.raw", date: day, identity: .some("10_raw"))
        let partners = [
            twin.sourcePath: [cardRaw.sourcePath],
            cardRaw.sourcePath: [twin.sourcePath],
        ]

        let preview = BatchClockPlanner.preview(
            items: [lone, twin, cardRaw, cardRawTwin],
            selection: BatchClockSelection(folders: ["/src/JPEGs"]),
            correction: .shift(seconds: -3 * 3_600),
            partners: partners,
            context: context
        )

        let byPath = Dictionary(uniqueKeysWithValues: preview.rows.map { ($0.sourcePath, $0) })
        XCTAssertEqual(Set(byPath.keys), [lone.sourcePath, twin.sourcePath, cardRaw.sourcePath, cardRawTwin.sourcePath])
        XCTAssertEqual(byPath[cardRaw.sourcePath]?.pairedWith, twin.sourcePath)
        XCTAssertEqual(byPath[cardRawTwin.sourcePath]?.pairedWith, cardRaw.sourcePath)
        for row in preview.rows { XCTAssertEqual(row.outcome, .changes, row.sourcePath) }
        XCTAssertEqual(preview.entries.count, 4)

        // If the twin's partner cannot change, the pair and every identical copy are left as they are.
        let undated = item("/src/Card/a.raw", date: nil, identity: .some("10_raw"))
        let blocked = BatchClockPlanner.preview(
            items: [lone, twin, undated],
            selection: BatchClockSelection(folders: ["/src/JPEGs"]),
            correction: .shift(seconds: -3 * 3_600),
            partners: partners,
            context: context
        )
        XCTAssertTrue(blocked.entries.isEmpty)
        let outcomes = Dictionary(uniqueKeysWithValues: blocked.rows.map { ($0.sourcePath, $0.outcome) })
        XCTAssertEqual(outcomes[undated.sourcePath], .skipped(.noDate))
        XCTAssertEqual(outcomes[twin.sourcePath], .skipped(.identicalCopyBlocks))
        XCTAssertEqual(outcomes[lone.sourcePath], .skipped(.identicalCopyBlocks))
    }

    func testTwinsOfAnUnselectedItemAreNotPulledIn() throws {
        let day = utc(2024, 6, 14, 20, 0, 0)
        // Neither of these is selected, so their twin relationship is irrelevant.
        let idleOne = item("/src/Idle/a.jpg", date: day, identity: .some("10_idle"), camera: "Phone")
        let idleTwin = item("/src/Idle2/a.jpg", date: day, identity: .some("10_idle"), camera: "Phone")
        // A partner (RAW beside the selected JPEG) is written too, so its exact copy joins as well (D-BCL-137).
        let jpeg = item("/src/Trip/IMG_1.JPG", date: day, identity: .some("10_jpeg"), camera: "Canon")
        let raw = item("/src/Trip/IMG_1.CR2", date: day, identity: .some("10_raw"))
        let rawTwin = item("/src/Backup/IMG_1.CR2", date: day, identity: .some("10_raw"), camera: "Phone")
        // The twin's own partner joins too (D-BCL-161), so the pair is not split.
        let rawTwinJpeg = item("/src/Backup/IMG_1.JPG", date: day, identity: .some("10_other_jpeg"), camera: "Phone")
        // A selected item that is not eligible pulls in nothing.
        let there = item("/src/There/b.jpg", date: day, status: .alreadyInDestination, identity: .some("10_there"), camera: "Canon")
        let thereTwin = item("/src/There2/b.jpg", date: day, identity: .some("10_there"), camera: "Phone")

        let preview = BatchClockPlanner.preview(
            items: [idleOne, idleTwin, jpeg, raw, rawTwin, rawTwinJpeg, there, thereTwin],
            selection: BatchClockSelection(cameraModels: ["Canon"]),
            correction: .shift(seconds: 60),
            partners: [
                jpeg.sourcePath: [raw.sourcePath], raw.sourcePath: [jpeg.sourcePath],
                rawTwin.sourcePath: [rawTwinJpeg.sourcePath], rawTwinJpeg.sourcePath: [rawTwin.sourcePath],
            ],
            context: context
        )

        XCTAssertEqual(
            Set(preview.rows.map(\.sourcePath)),
            [jpeg.sourcePath, raw.sourcePath, rawTwin.sourcePath, rawTwinJpeg.sourcePath, there.sourcePath]
        )
        let rawTwinRow = try XCTUnwrap(preview.rows.first { $0.sourcePath == rawTwin.sourcePath })
        XCTAssertEqual(rawTwinRow.pairedWith, raw.sourcePath)
        XCTAssertEqual(rawTwinRow.outcome, .changes)
        XCTAssertEqual(preview.selectedCount, 2)
        XCTAssertEqual(preview.partnerCount, 3)
    }

    func testGroupWithAnUnchangedTwinIsSkippedAsAWhole() throws {
        // One copy is already on the target day at the same time, so Set Date would leave it as it is,
        // and the planner would give it the other copy's new date. The whole group is left alone.
        let target = utc(2024, 7, 4, 10, 0, 0)
        let onTarget = item("/src/A/a.jpg", date: target, identity: .some("10_same"))
        let elsewhere = item("/src/B/a.jpg", date: utc(2024, 6, 14, 10, 0, 0), identity: .some("10_same"))
        let alone = item("/src/C/c.jpg", date: utc(2024, 6, 14, 10, 0, 0))
        // A group that is entirely on the target day is just unchanged, not blocked.
        let settledOne = item("/src/D/d.jpg", date: target, identity: .some("10_settled"))
        let settledTwo = item("/src/E/d.jpg", date: target, identity: .some("10_settled"))

        let preview = BatchClockPlanner.preview(
            items: [onTarget, elsewhere, alone, settledOne, settledTwo],
            selection: BatchClockSelection(),
            correction: .assignDay(year: 2024, month: 7, day: 4),
            partners: [:],
            context: context
        )

        let byPath = Dictionary(uniqueKeysWithValues: preview.rows.map { ($0.sourcePath, $0) })
        for blocked in [onTarget, elsewhere] {
            let row = try XCTUnwrap(byPath[blocked.sourcePath])
            XCTAssertEqual(row.outcome, .skipped(.identicalCopyBlocks), blocked.sourcePath)
            XCTAssertNil(row.newDate)
            XCTAssertNil(row.newDayBucket)
            XCTAssertNil(row.newFolder)
            XCTAssertNotNil(row.oldDate)
            XCTAssertNotNil(row.oldFolder)
            XCTAssertFalse(row.movesToAnotherFolder)
        }
        XCTAssertEqual(byPath[alone.sourcePath]?.outcome, .changes)
        XCTAssertEqual(byPath[settledOne.sourcePath]?.outcome, .unchanged)
        XCTAssertEqual(byPath[settledTwo.sourcePath]?.outcome, .unchanged)
        XCTAssertEqual(preview.entries.map(\.sourcePath), [alone.sourcePath])
        XCTAssertEqual(preview.skippedCount(.identicalCopyBlocks), 2)
        XCTAssertEqual(preview.changeCount, 1)
    }

    func testGroupWithAnUndatedTwinIsSkippedAsAWhole() throws {
        let dated = item("/src/A/a.jpg", date: utc(2024, 6, 14, 10, 0, 0), identity: .some("10_same"))
        let undated = item("/src/B/a.jpg", date: nil, identity: .some("10_same"))
        let unreadableTwin = item("/src/C/a.jpg", date: utc(2024, 6, 14, 10, 0, 0), status: .alreadyInDestination, identity: .some("10_pair"))
        let pairedSelected = item("/src/D/a.jpg", date: utc(2024, 6, 14, 10, 0, 0), identity: .some("10_pair"))
        let outOfRangeTwin = item("/src/E/a.jpg", date: utc(2100, 12, 31, 23, 30, 0), identity: .some("10_edge"))
        let inRangeTwin = item("/src/F/a.jpg", date: utc(2024, 6, 14, 10, 0, 0), identity: .some("10_edge"))

        let preview = BatchClockPlanner.preview(
            items: [dated, undated, unreadableTwin, pairedSelected, outOfRangeTwin, inRangeTwin],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 3_600),
            partners: [:],
            context: context
        )

        XCTAssertEqual(preview.rows.count, 6)
        for row in preview.rows {
            XCTAssertEqual(row.outcome, .skipped(.identicalCopyBlocks), row.sourcePath)
            XCTAssertNil(row.newFolder, row.sourcePath)
        }
        XCTAssertTrue(preview.entries.isEmpty)
        XCTAssertEqual(preview.skippedCount(.identicalCopyBlocks), 6)
        XCTAssertEqual(preview.changeCount, 0)
        // The undated twin keeps the unknown-date folder as its current folder.
        XCTAssertEqual(preview.rows.first { $0.sourcePath == undated.sourcePath }?.oldFolder, "/dest/Unknown_Date")
    }

    // MARK: - The press requirement

    func testPreviewListsOldAndNewDateAndFolderForEveryItem() throws {
        var items: [PreviewReviewItem] = []
        var partners: [String: [String]] = [:]
        let base = utc(2024, 6, 14, 21, 0, 0)

        // 200 items on the chosen camera: 150 ready, 15 exact copies, 15 already there, 10 unreadable, 10 undated.
        for index in 0..<150 {
            items.append(item(
                String(format: "/src/Trip/Day%02d/a%03d.jpg", index % 7, index),
                date: base.addingTimeInterval(TimeInterval(index * 900)),
                offset: index % 3 == 0 ? 5 * 3_600 : nil,
                camera: "Cam A"
            ))
        }
        for index in 0..<15 {
            items.append(item(
                String(format: "/src/Trip/Copies/d%03d.jpg", index),
                date: base.addingTimeInterval(TimeInterval(index * 4_000)),
                status: .duplicate,
                camera: "Cam A"
            ))
        }
        for index in 0..<15 {
            items.append(item(
                String(format: "/src/Trip/There/t%03d.jpg", index),
                date: base,
                status: .alreadyInDestination,
                camera: "Cam A"
            ))
        }
        for index in 0..<10 {
            items.append(item(
                String(format: "/src/Trip/Broken/h%03d.jpg", index),
                date: base,
                status: .hashError,
                identity: .some(nil),
                camera: "Cam A"
            ))
        }
        for index in 0..<10 {
            items.append(item(String(format: "/src/Trip/Undated/u%03d.jpg", index), date: nil, camera: "Cam A"))
        }
        // 80 partners on another camera, each travelling with one of the first 80 ready items.
        for index in 0..<80 {
            let primary = items[index].sourcePath
            let partnerPath = String(format: "/src/Trip/Partners/p%03d.cr2", index)
            let status: PreviewReviewStatus = index < 60 ? .ready : (index < 70 ? .alreadyInDestination : .hashError)
            items.append(item(
                partnerPath,
                date: base.addingTimeInterval(TimeInterval(index * 900 + 1)),
                status: status,
                identity: status == .hashError ? .some(nil) : nil,
                camera: "Cam B"
            ))
            partners[primary] = [partnerPath]
            partners[partnerPath] = [primary]
        }
        // Items nobody selected.
        for index in 0..<30 {
            items.append(item(String(format: "/src/Elsewhere/e%03d.jpg", index), date: base, camera: "Cam C"))
        }

        let preview = BatchClockPlanner.preview(
            items: items,
            selection: BatchClockSelection(cameraModels: ["Cam A"]),
            correction: .shift(seconds: 3 * 3_600 + 12 * 60),
            partners: partners,
            context: context
        )

        XCTAssertEqual(preview.selectedCount, 200)
        XCTAssertEqual(preview.partnerCount, 80)
        XCTAssertEqual(preview.rows.count, preview.selectedCount + preview.partnerCount)
        XCTAssertEqual(preview.rows.count, 280)
        XCTAssertGreaterThan(preview.rows.count, 250, "nothing may be dropped past the review panel's 250 rows")
        XCTAssertEqual(Set(preview.rows.map(\.sourcePath)).count, 280)
        XCTAssertEqual(preview.rows.map(\.sourcePath), preview.rows.map(\.sourcePath).sorted())
        XCTAssertFalse(preview.rows.contains { $0.sourcePath.hasPrefix("/src/Elsewhere") })

        var changes = 0
        var skipped = 0
        for row in preview.rows {
            switch row.outcome {
            case .changes, .unchanged:
                changes += row.outcome == .changes ? 1 : 0
                XCTAssertNotNil(row.oldDate, row.sourcePath)
                XCTAssertNotNil(row.newDate, row.sourcePath)
                XCTAssertNotNil(row.oldDayBucket, row.sourcePath)
                XCTAssertNotNil(row.newDayBucket, row.sourcePath)
                XCTAssertNotNil(row.oldFolder, row.sourcePath)
                XCTAssertNotNil(row.newFolder, row.sourcePath)
            case .skipped:
                skipped += 1
            }
        }
        XCTAssertEqual(changes, preview.changeCount)
        XCTAssertEqual(skipped, preview.skippedCount)
        // 150 ready + 15 copies selected; 60 ready partners. The 20 selected items whose partner is
        // already in the library or unreadable stay with that partner (rule 3b).
        XCTAssertEqual(preview.changeCount, 150 + 15 + 60 - 20)
        XCTAssertEqual(preview.skippedCount(.partnerBlocks), 20)
        XCTAssertEqual(preview.skippedCount(.alreadyInLibrary), 15 + 10)
        XCTAssertEqual(preview.skippedCount(.unreadable), 10 + 10)
        XCTAssertEqual(preview.skippedCount(.noDate), 10)
        XCTAssertEqual(preview.entries.count, preview.changeCount)
        XCTAssertGreaterThan(preview.movingCount, 0)
        XCTAssertLessThanOrEqual(preview.movingCount, preview.changeCount)
    }

    // MARK: - Folder structures

    /// The sheet promises the folder the planner uses (INV-36): a chosen folder of
    /// a several-folder source names no event (chronoframe-planning#139).
    // AGENTS-INVARIANT: 36
    func testChosenFoldersNameNoEventInTheClockPreview() {
        let context = BatchClockContext(
            sourceRoot: "/staging", destinationRoot: "/dest", folderStructure: .yyyyMonEvent,
            sourceFolders: ["/cards/A", "/cards/B/"]
        )
        func folder(_ path: String) -> String {
            BatchClockPlanner.destinationFolder(
                sourcePath: path, date: utc(2024, 6, 14, 9, 0, 0), bucketTimeZoneOffsetSeconds: 0,
                isExactCopy: false, eventName: nil, context: context
            )
        }
        XCTAssertEqual(folder("/cards/A/a.jpg"), "/dest/2024/Jun")
        XCTAssertEqual(folder("/cards/B/b.jpg"), "/dest/2024/Jun")
        XCTAssertEqual(folder("/cards/A/Trip/c.jpg"), "/dest/2024/Jun/Trip")
        XCTAssertEqual(folder("/cards/A/Photos from 2019/d.jpg"), "/dest/2024/Jun")
    }

    func testYearMonthEventStructureUsesTheAcceptedEventName() throws {
        let eventContext = BatchClockContext(sourceRoot: "/src", destinationRoot: "/dest", folderStructure: .yyyyMonEvent)
        let named = item("/src/Trip/a.jpg", date: utc(2024, 6, 14, 9, 0, 0), event: "June Trip")
        let byFolder = item("/src/Trip/b.jpg", date: utc(2024, 6, 14, 9, 0, 0))
        let atRoot = item("/src/c.jpg", date: utc(2024, 6, 14, 9, 0, 0))
        let copy = item("/src/Trip/d.jpg", date: utc(2024, 6, 14, 9, 0, 0), status: .duplicate, event: "June Trip")

        let preview = BatchClockPlanner.preview(
            items: [named, byFolder, atRoot, copy],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 30 * 86_400),
            partners: [:],
            context: eventContext
        )

        let byPath = Dictionary(uniqueKeysWithValues: preview.rows.map { ($0.sourcePath, $0) })
        XCTAssertEqual(byPath[named.sourcePath]?.oldFolder, "/dest/2024/Jun/June Trip")
        XCTAssertEqual(byPath[named.sourcePath]?.newFolder, "/dest/2024/Jul/June Trip")
        // Without an accepted name the folder under the source root names the event.
        XCTAssertEqual(byPath[byFolder.sourcePath]?.oldFolder, "/dest/2024/Jun/Trip")
        XCTAssertEqual(byPath[byFolder.sourcePath]?.newFolder, "/dest/2024/Jul/Trip")
        XCTAssertEqual(byPath[atRoot.sourcePath]?.newFolder, "/dest/2024/Jul")
        XCTAssertEqual(byPath[copy.sourcePath]?.newFolder, "/dest/Duplicate/2024/Jul/June Trip")

        XCTAssertEqual(
            BatchClockPlanner.destinationFolder(
                sourcePath: "/src/Trip/a.jpg",
                date: utc(2024, 6, 14, 9, 0, 0),
                bucketTimeZoneOffsetSeconds: nil,
                isExactCopy: false,
                eventName: "June Trip",
                context: eventContext
            ),
            "/dest/2024/Jun/June Trip"
        )
    }

    func testFlatStructureKeepsTheFolderButChangesTheDate() throws {
        let flat = BatchClockContext(sourceRoot: "/src", destinationRoot: "/dest", folderStructure: .flat)
        let one = item("/src/a.jpg", date: utc(2024, 6, 14, 9, 0, 0))

        let preview = BatchClockPlanner.preview(
            items: [one],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 5 * 86_400),
            partners: [:],
            context: flat
        )

        let row = try XCTUnwrap(preview.rows.first)
        XCTAssertEqual(row.outcome, .changes)
        XCTAssertEqual(row.oldFolder, "/dest")
        XCTAssertEqual(row.newFolder, "/dest")
        XCTAssertFalse(row.movesToAnotherFolder)
        XCTAssertEqual(row.oldDayBucket, "2024-06-14")
        XCTAssertEqual(row.newDayBucket, "2024-06-19")
        XCTAssertEqual(preview.entries.count, 1)
        XCTAssertEqual(preview.movingCount, 0)
    }

    // MARK: - Choices

    func testChoicesForFoldersCountItemsBeneathEachFolder() throws {
        let day = utc(2024, 6, 14, 9, 0, 0)
        let items = [
            item("/src/Trip/Day1/a.jpg", date: day),
            item("/src/Trip/Day1/b.jpg", date: day, status: .alreadyInDestination),
            item("/src/Trip/Day2/c.jpg", date: day),
            item("/src/Trip/d.jpg", date: day),
            item("/src/Other/x/y/e.jpg", date: day),
            item("/src/root.jpg", date: day),
            item("/elsewhere/f.jpg", date: day),
            item("/srcother/g.jpg", date: day),
        ]

        let choices = BatchClockPlanner.choices(forFoldersIn: items, sourceRoot: "/src")

        XCTAssertEqual(
            choices.map(\.id),
            [
                "/src/Other", "/src/Other/x", "/src/Other/x/y",
                "/src/Trip", "/src/Trip/Day1", "/src/Trip/Day2",
            ]
        )
        XCTAssertEqual(choices.map(\.itemCount), [1, 1, 1, 4, 2, 1])
        XCTAssertEqual(
            choices.map(\.title),
            ["Other", "Other/x", "Other/x/y", "Trip", "Trip/Day1", "Trip/Day2"]
        )

        // A trailing slash on the root changes nothing.
        XCTAssertEqual(BatchClockPlanner.choices(forFoldersIn: items, sourceRoot: "/src/").map(\.id), choices.map(\.id))
        XCTAssertTrue(BatchClockPlanner.choices(forFoldersIn: [], sourceRoot: "/src").isEmpty)
    }

    func testChoicesForCamerasSortByCountWithUnknownLast() throws {
        let day = utc(2024, 6, 14, 9, 0, 0)
        var items: [PreviewReviewItem] = []
        for index in 0..<3 { items.append(item("/src/a\(index).jpg", date: day, camera: "Zeta Cam")) }
        for index in 0..<3 { items.append(item("/src/b\(index).jpg", date: day, camera: "Alpha Cam")) }
        items.append(item("/src/c.jpg", date: day, camera: "Solo Cam"))
        for index in 0..<5 {
            items.append(item("/src/u\(index).jpg", date: day, camera: index.isMultiple(of: 2) ? nil : ""))
        }

        let choices = BatchClockPlanner.choices(forCamerasIn: items)

        XCTAssertEqual(choices.map(\.id), ["Alpha Cam", "Zeta Cam", "Solo Cam", BatchClockSelection.unknownCamera])
        XCTAssertEqual(choices.map(\.itemCount), [3, 3, 1, 5])
        XCTAssertEqual(choices.map(\.title), ["Alpha Cam", "Zeta Cam", "Solo Cam", ""], "the app names the unknown-camera choice")

        let noUnknown = BatchClockPlanner.choices(forCamerasIn: [items[0]])
        XCTAssertEqual(noUnknown.map(\.id), ["Zeta Cam"])
    }

    // MARK: - Corrections, determinism, entries

    func testCorrectionBoundsAreEnforced() throws {
        XCTAssertEqual(BatchClockCorrection.maxShiftSeconds, 315_576_000)
        XCTAssertTrue(BatchClockCorrection.shift(seconds: 0).isValid)
        XCTAssertTrue(BatchClockCorrection.shift(seconds: 315_576_000).isValid)
        XCTAssertTrue(BatchClockCorrection.shift(seconds: -315_576_000).isValid)
        XCTAssertFalse(BatchClockCorrection.shift(seconds: 315_576_001).isValid)
        XCTAssertFalse(BatchClockCorrection.shift(seconds: -315_576_001).isValid)
        XCTAssertFalse(BatchClockCorrection.shift(seconds: Int.max).isValid)
        XCTAssertFalse(BatchClockCorrection.shift(seconds: Int.min).isValid)

        XCTAssertTrue(BatchClockCorrection.assignDay(year: 2024, month: 2, day: 29).isValid)
        XCTAssertFalse(BatchClockCorrection.assignDay(year: 2023, month: 2, day: 29).isValid)
        XCTAssertFalse(BatchClockCorrection.assignDay(year: 2024, month: 4, day: 31).isValid)
        XCTAssertFalse(BatchClockCorrection.assignDay(year: 2024, month: 13, day: 1).isValid)
        XCTAssertFalse(BatchClockCorrection.assignDay(year: 2024, month: 0, day: 1).isValid)
        XCTAssertFalse(BatchClockCorrection.assignDay(year: 2024, month: 6, day: 0).isValid)
        XCTAssertTrue(BatchClockCorrection.assignDay(year: 1900, month: 1, day: 1).isValid)
        XCTAssertFalse(BatchClockCorrection.assignDay(year: 1899, month: 12, day: 31).isValid)
        XCTAssertTrue(BatchClockCorrection.assignDay(year: 2100, month: 12, day: 31).isValid)
        XCTAssertFalse(BatchClockCorrection.assignDay(year: 2101, month: 1, day: 1).isValid)

        XCTAssertEqual(BatchClockCorrection.shift(seconds: 5).kind, "shift")
        XCTAssertEqual(BatchClockCorrection.assignDay(year: 2024, month: 7, day: 4).kind, "assignDay")

        let encoded = try JSONEncoder().encode(BatchClockCorrection.assignDay(year: 2024, month: 7, day: 4))
        XCTAssertEqual(
            try JSONDecoder().decode(BatchClockCorrection.self, from: encoded),
            .assignDay(year: 2024, month: 7, day: 4)
        )

        // An invalid correction writes nothing: every eligible item is listed as skipped.
        let items = [item("/src/a.jpg", date: utc(2024, 6, 14, 9, 0, 0)), item("/src/b.jpg", date: nil)]
        for correction in [
            BatchClockCorrection.shift(seconds: 315_576_001),
            BatchClockCorrection.assignDay(year: 2023, month: 2, day: 30),
        ] {
            let preview = BatchClockPlanner.preview(
                items: items,
                selection: BatchClockSelection(),
                correction: correction,
                partners: [:],
                context: context
            )
            XCTAssertEqual(preview.rows.map(\.outcome), [.skipped(.outOfRange), .skipped(.outOfRange)])
            XCTAssertTrue(preview.entries.isEmpty)
            XCTAssertEqual(preview.changeCount, 0)
        }
    }

    func testPreviewIsDeterministic() throws {
        var items: [PreviewReviewItem] = []
        for index in 0..<40 {
            let status: PreviewReviewStatus = index % 9 == 0 ? .duplicate : .ready
            let offset: Int? = index % 2 == 0 ? 3_600 : nil
            let camera: String? = index % 3 == 0 ? "Cam" : nil
            let date = utc(2024, 6, 14, 9, 0, 0).addingTimeInterval(TimeInterval(index * 1_234))
            items.append(item("/src/Trip\(index % 4)/f\(index).jpg", date: date, offset: offset, status: status, camera: camera))
        }
        let partners = ["/src/Trip1/f9.jpg": ["/src/Trip2/f10.jpg"], "/src/Trip2/f10.jpg": ["/src/Trip1/f9.jpg"]]
        let selection = BatchClockSelection(folders: ["/src/Trip1"], cameraModels: ["Cam"])

        let first = BatchClockPlanner.preview(
            items: items,
            selection: selection,
            correction: .shift(seconds: 90_000),
            partners: partners,
            context: context
        )
        let second = BatchClockPlanner.preview(
            items: items.reversed(),
            selection: selection,
            correction: .shift(seconds: 90_000),
            partners: partners,
            context: context
        )
        let third = BatchClockPlanner.preview(
            items: items.shuffled(),
            selection: selection,
            correction: .shift(seconds: 90_000),
            partners: partners,
            context: context
        )

        XCTAssertEqual(first, second)
        XCTAssertEqual(first, third)
        XCTAssertEqual(first.selectedCount, 3)
        XCTAssertEqual(first.partnerCount, 1)
    }

    func testEntriesCarryOnlyChangingRows() throws {
        let instant = utc(2024, 6, 14, 9, 0, 0)
        let changing = item("/src/b-changing.jpg", date: instant, offset: 5 * 3_600)
        let alsoChanging = item("/src/a-changing.jpg", date: instant)
        let there = item("/src/c-there.jpg", date: instant, status: .alreadyInDestination)
        let undated = item("/src/d-undated.jpg", date: nil)
        let broken = item("/src/e-broken.jpg", date: instant, status: .hashError, identity: .some(nil))

        let preview = BatchClockPlanner.preview(
            items: [changing, alsoChanging, there, undated, broken],
            selection: BatchClockSelection(),
            correction: .shift(seconds: 60),
            partners: [:],
            context: context
        )

        XCTAssertEqual(preview.entries.map(\.sourcePath), ["/src/a-changing.jpg", "/src/b-changing.jpg"])
        XCTAssertEqual(preview.entries.map(\.captureDate), [instant.addingTimeInterval(60), instant.addingTimeInterval(60)])
        XCTAssertEqual(preview.entries.map(\.bucketTimeZoneOffsetSeconds), [0, 5 * 3_600])
        XCTAssertEqual(
            preview.entries.map(\.identity),
            [alsoChanging, changing].compactMap { $0.identityRawValue.flatMap(FileIdentity.init(rawValue:)) }
        )
        XCTAssertEqual(preview.changeCount, 2)
        XCTAssertEqual(preview.skippedCount, 3)
        XCTAssertEqual(preview.rows.count, 5)
    }

    // MARK: - Fixtures

    /// `identity`: omit for a unique identity derived from the path, `.some(nil)` for none, `.some(raw)` for a raw value.
    private func item(
        _ path: String,
        date: Date?,
        offset: Int? = nil,
        status: PreviewReviewStatus = .ready,
        identity: String?? = nil,
        camera: String? = nil,
        event: String? = nil
    ) -> PreviewReviewItem {
        let rawIdentity: String?
        switch identity {
        case .none:
            rawIdentity = "10_" + path.replacingOccurrences(of: "/", with: "-")
        case .some(let explicit):
            rawIdentity = explicit
        }
        return PreviewReviewItem(
            sourcePath: path,
            identityRawValue: rawIdentity,
            resolvedDate: date,
            dateSource: date == nil ? .unknown : .photoMetadata,
            dateConfidence: date == nil ? .unknown : .high,
            plannedDestinationPath: nil,
            status: status,
            issues: [],
            acceptedEventName: event,
            bucketTimeZoneOffsetSeconds: offset,
            cameraModel: camera
        )
    }

    private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let components = DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        )
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }
}
