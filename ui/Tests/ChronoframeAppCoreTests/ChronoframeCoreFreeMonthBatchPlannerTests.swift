import Foundation
import XCTest
@testable import ChronoframeCore

/// Covers the free whole month planner (FRX C-05, D-FRX-13): a month is only
/// ever a proposal, and it never includes exact copies or undated files.
final class ChronoframeCoreFreeMonthBatchPlannerTests: XCTestCase {
    private func transfer(
        _ name: String,
        bucket: String,
        isDuplicate: Bool = false
    ) -> PlannedTransfer {
        PlannedTransfer(
            sourcePath: "/Volumes/Card/\(name)",
            destinationPath: "/Volumes/Archive/\(bucket)/\(name)",
            identity: FileIdentity(size: Int64(name.count), digest: "digest-\(name)"),
            dateBucket: bucket,
            isDuplicate: isDuplicate
        )
    }

    private func result(
        _ transfers: [PlannedTransfer],
        companionOwners: [String: String] = [:]
    ) -> DryRunPlanningResult {
        DryRunPlanningResult(
            discoveredSourceCount: transfers.count,
            destinationIndexedCount: 0,
            sourceHashedCount: transfers.count,
            copyPlan: CopyPlanResult(
                transfers: transfers,
                counts: CopyPlanCounts(newCount: transfers.filter { !$0.isDuplicate }.count),
                warningMessages: [],
                sequenceState: SequenceCounterState()
            ),
            companionOwners: companionOwners
        )
    }

    /// `count` new photos on each of the given days of one month.
    private func photos(_ prefix: String, day: String, count: Int) -> [PlannedTransfer] {
        (0..<count).map { transfer("\(prefix)-\($0).jpg", bucket: day) }
    }

    // MARK: - Month keys

    func testMonthKeyFromDateBucket() {
        XCTAssertEqual(FreeMonthBatchPlanner.monthKey(forDateBucket: "2026-10-14"), "2026-10")
        XCTAssertEqual(FreeMonthBatchPlanner.monthKey(forDateBucket: "1999-01-01"), "1999-01")
    }

    func testMonthKeyNilForUnknownDate() {
        XCTAssertNil(FreeMonthBatchPlanner.monthKey(forDateBucket: "Unknown_Date"))
        XCTAssertNil(FreeMonthBatchPlanner.monthKey(forDateBucket: ""))
        XCTAssertNil(FreeMonthBatchPlanner.monthKey(forDateBucket: "2026-10"))
        XCTAssertNil(FreeMonthBatchPlanner.monthKey(forDateBucket: "2026/10/14"))
        XCTAssertNil(FreeMonthBatchPlanner.monthKey(forDateBucket: "2026-1a-14"))
    }

    // MARK: - Counting

    func testMonthCountsExcludeExactCopiesAndUndated() {
        let plan = result([
            transfer("a.jpg", bucket: "2026-10-01"),
            transfer("b.jpg", bucket: "2026-10-02"),
            transfer("copy.jpg", bucket: "2026-10-02", isDuplicate: true),
            transfer("c.jpg", bucket: "2026-09-30"),
            transfer("undated.jpg", bucket: "Unknown_Date"),
        ])

        XCTAssertEqual(
            FreeMonthBatchPlanner.newFilesByMonth(for: plan),
            ["2026-10": 2, "2026-09": 1]
        )
    }

    func testMonthCountsIncludeCompanionsOfNewFiles() {
        let owner = transfer("a.jpg", bucket: "2026-10-01")
        let companion = transfer("a.xmp", bucket: "2026-10-01")
        let copy = transfer("copy.jpg", bucket: "2026-10-03", isDuplicate: true)
        let copyCompanion = transfer("copy.xmp", bucket: "2026-10-03")
        let plan = result(
            [owner, companion, copy, copyCompanion],
            companionOwners: [
                companion.sourcePath: owner.sourcePath,
                copyCompanion.sourcePath: copy.sourcePath,
            ]
        )

        XCTAssertEqual(
            FreeMonthBatchPlanner.newFilesByMonth(for: plan),
            ["2026-10": 2],
            "the new photo and its sidecar count; an exact copy and its sidecar do not"
        )
    }

    // MARK: - Options

    func testOptionsNewestFirstWithFits() {
        let options = FreeMonthBatchPlanner.options(
            newFilesByMonth: ["2026-08": 40, "2026-10": 600, "2026-09": 120],
            remaining: 150
        )

        XCTAssertEqual(options.map(\.key), ["2026-10", "2026-09", "2026-08"])
        XCTAssertEqual(options.map(\.fileCount), [600, 120, 40])
        XCTAssertEqual(options.map(\.fits), [false, true, true])
        XCTAssertEqual(options.first?.id, "2026-10")
    }

    func testOptionsEmptyWhenNothingRemains() {
        XCTAssertTrue(FreeMonthBatchPlanner.options(newFilesByMonth: ["2026-10": 5], remaining: 0).isEmpty)
        XCTAssertTrue(FreeMonthBatchPlanner.options(newFilesByMonth: ["2026-10": 5], remaining: -3).isEmpty)
    }

    func testSuggestedOptionIsNewestThatFits() {
        let options = FreeMonthBatchPlanner.options(
            newFilesByMonth: ["2026-08": 40, "2026-10": 600, "2026-09": 120],
            remaining: 150
        )

        XCTAssertEqual(FreeMonthBatchPlanner.suggestedOption(options)?.key, "2026-09")
    }

    func testSuggestedOptionFallsBackToNewestMonth() {
        let options = FreeMonthBatchPlanner.options(
            newFilesByMonth: ["2026-08": 400, "2026-10": 600],
            remaining: 150
        )

        let suggested = FreeMonthBatchPlanner.suggestedOption(options)

        XCTAssertEqual(suggested?.key, "2026-10")
        XCTAssertEqual(suggested?.fits, false)
        XCTAssertNil(FreeMonthBatchPlanner.suggestedOption([]))
    }

    // MARK: - Selecting

    func testSelectWholeMonthWhenItFits() {
        let plan = result(
            photos("oct1", day: "2026-10-01", count: 3)
                + photos("oct2", day: "2026-10-02", count: 2)
                + photos("sep", day: "2026-09-30", count: 4)
        )

        let selected = FreeMonthBatchPlanner.select(from: plan, monthKey: "2026-10", limit: 5)

        XCTAssertEqual(selected.count, 5)
        XCTAssertTrue(selected.allSatisfy { $0.dateBucket.hasPrefix("2026-10") })
        XCTAssertEqual(selected, FreeTestBatchPlanner.inBatchOrder(selected), "in batch order")
    }

    func testSelectWholeDaysWhenMonthTooLarge() {
        let plan = result(
            photos("d1", day: "2026-10-01", count: 3)
                + photos("d2", day: "2026-10-02", count: 3)
                + photos("d3", day: "2026-10-03", count: 3)
        )

        let selected = FreeMonthBatchPlanner.select(from: plan, monthKey: "2026-10", limit: 7)

        XCTAssertEqual(selected.count, 6, "days 1 and 2 fit whole; day 3 would pass the limit")
        XCTAssertEqual(Set(selected.map(\.dateBucket)), ["2026-10-01", "2026-10-02"])
    }

    func testSelectWithinFirstDayWhenDayTooLarge() {
        let plan = result(
            photos("d1", day: "2026-10-01", count: 10)
                + photos("d2", day: "2026-10-02", count: 2)
        )

        let selected = FreeMonthBatchPlanner.select(from: plan, monthKey: "2026-10", limit: 4)

        XCTAssertEqual(selected.count, 4)
        XCTAssertEqual(Set(selected.map(\.dateBucket)), ["2026-10-01"])
        XCTAssertEqual(
            selected.map(\.sourcePath),
            (0..<4).map { "/Volumes/Card/d1-\($0).jpg" },
            "the first owners of that day in path order"
        )
    }

    func testSelectNeverExceedsLimit() {
        let plan = result(
            photos("a", day: "2026-10-01", count: 5)
                + photos("b", day: "2026-10-02", count: 7)
                + photos("c", day: "2026-10-09", count: 1)
        )

        for limit in -1...20 {
            let selected = FreeMonthBatchPlanner.select(from: plan, monthKey: "2026-10", limit: limit)
            XCTAssertLessThanOrEqual(selected.count, max(0, limit), "limit \(limit)")
        }
        XCTAssertTrue(FreeMonthBatchPlanner.select(from: plan, monthKey: "2026-10", limit: 0).isEmpty)
        XCTAssertTrue(FreeMonthBatchPlanner.select(from: plan, monthKey: "2026-11", limit: 20).isEmpty)
    }

    func testSelectKeepsCompanionsWithOwners() {
        // Day 1: two owners, each with a sidecar (4 files). Day 2: one owner.
        let a = transfer("a.jpg", bucket: "2026-10-01")
        let aSidecar = transfer("a.xmp", bucket: "2026-10-01")
        let b = transfer("b.jpg", bucket: "2026-10-01")
        let bSidecar = transfer("b.xmp", bucket: "2026-10-01")
        let c = transfer("c.jpg", bucket: "2026-10-02")
        let plan = result(
            [a, aSidecar, b, bSidecar, c],
            companionOwners: [
                aSidecar.sourcePath: a.sourcePath,
                bSidecar.sourcePath: b.sourcePath,
            ]
        )

        // Limit 3 cannot hold day 1 whole (4), so owners are taken in order while
        // they fit: a with its sidecar (2); b with its sidecar would make 4.
        let selected = FreeMonthBatchPlanner.select(from: plan, monthKey: "2026-10", limit: 3)

        XCTAssertEqual(Set(selected.map(\.sourcePath)), [a.sourcePath, aSidecar.sourcePath])

        let whole = FreeMonthBatchPlanner.select(from: plan, monthKey: "2026-10", limit: 5)
        XCTAssertEqual(whole.count, 5)

        let daysOnly = FreeMonthBatchPlanner.select(from: plan, monthKey: "2026-10", limit: 4)
        XCTAssertEqual(
            Set(daysOnly.map(\.sourcePath)),
            [a.sourcePath, aSidecar.sourcePath, b.sourcePath, bSidecar.sourcePath]
        )
    }

    func testSelectNeverIncludesExactCopies() {
        let plan = result(
            photos("new", day: "2026-10-01", count: 2) + [
                transfer("copy-1.jpg", bucket: "2026-10-01", isDuplicate: true),
                transfer("copy-2.jpg", bucket: "2026-10-02", isDuplicate: true),
                transfer("undated.jpg", bucket: "Unknown_Date"),
            ]
        )

        let selected = FreeMonthBatchPlanner.select(from: plan, monthKey: "2026-10", limit: 50)

        XCTAssertEqual(selected.count, 2)
        XCTAssertFalse(selected.contains { $0.isDuplicate })
        XCTAssertFalse(selected.contains { $0.dateBucket == "Unknown_Date" })
    }
}
