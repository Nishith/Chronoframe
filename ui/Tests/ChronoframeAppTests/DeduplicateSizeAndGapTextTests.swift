import XCTest
@testable import ChronoframeApp
@testable import ChronoframeCore

@MainActor
final class DeduplicateSizeAndGapTextTests: XCTestCase {
    private let english = Locale(identifier: "en_US")

    func testSmallSizesReadInKilobytes() {
        XCTAssertEqual(DeduplicateView.commitFooterDetail(byteCount: 8_000, hardDelete: false), "≈ 8 KB recoverable")

        let cluster = DuplicateCluster(kind: .exactDuplicate, members: [], suggestedKeeperIDs: [], bytesIfPruned: 8_000)
        XCTAssertTrue(
            DeduplicateAccessibilityText.rapidTriageValue(cluster: cluster, reclaimableBytes: 8_000).hasPrefix("8 KB reclaimable")
        )

        let summary = DeduplicateCommitSummary(
            deletedCount: 1, failedCount: 0, bytesReclaimed: 8_000, receiptPath: nil, hardDelete: false
        )
        XCTAssertEqual(DeduplicateView.completedStatusCopy(for: summary).message, "Moved 1 file to Trash · 8 KB recoverable")
        XCTAssertEqual(DeduplicateByteCount.string(1_500_000_000), "1.5 GB", "Large sizes are unchanged")
    }

    func testLongTimeGapsReadInDaysMonthsAndYears() {
        let day: TimeInterval = 86_400
        let cases: [(seconds: TimeInterval, expected: String)] = [
            (59.6, "1.0 min"),
            (59.98 * 60, "1.0 hr"),
            (23 * 3_600, "23.0 hr"),
            (23.97 * 3_600, "1 day"),
            (day, "1 day"),
            (47 * 3_600, "2 days"),
            (29 * day, "29 days"),
            (31 * day, "1 month"),
            (5_519.4 * 3_600, "8 months"),
            (340 * day, "11 months"),
            (364 * day, "1 year"),
            (366 * day, "1 year"),
            (1.99 * 365.25 * day, "2 years"),
            (800 * day, "2 years"),
        ]
        for gap in cases {
            XCTAssertEqual(
                MatchReasonFormatter.warningSummary(.largeTimeGap(seconds: gap.seconds), locale: english),
                "Taken \(gap.expected) apart"
            )
        }
    }
}
