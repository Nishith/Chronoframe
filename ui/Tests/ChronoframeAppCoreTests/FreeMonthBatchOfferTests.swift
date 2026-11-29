import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// The free whole month, as a refusal or a request carries it (FRX C-06).
///
/// A month is only ever proposed here. Nothing in these builders copies,
/// reserves or authorizes anything; they only decide which files the sheet
/// will list for confirmation.
final class FreeMonthBatchOfferTests: XCTestCase {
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

    private func result(_ transfers: [PlannedTransfer]) -> DryRunPlanningResult {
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
            companionOwners: [:]
        )
    }

    private func photos(_ prefix: String, day: String, count: Int) -> [PlannedTransfer] {
        (0..<count).map { transfer("\(prefix)-\($0).jpg", bucket: day) }
    }

    /// October 6, September 3, August 2: eleven new files in all.
    private var threeMonths: DryRunPlanningResult {
        result(
            photos("oct", day: "2026-10-05", count: 6)
                + photos("sep", day: "2026-09-12", count: 3)
                + photos("aug", day: "2026-08-20", count: 2)
        )
    }

    private func refusal(requested: Int, remaining: Int) -> TrialAuthorizationError {
        TrialAuthorizationError(
            refusal: .allowanceSpent(TrialRefusal(meter: .organize, requested: requested, remaining: remaining))
        )
    }

    // MARK: - Refusal path

    func testRefusalOffersNewestMonthThatFits() {
        let plan = threeMonths
        let offered = TrialAuthorizationError.offeringFreeMonthBatch(
            refusal(requested: 11, remaining: 4),
            result: plan
        ).offeredBatch

        XCTAssertEqual(offered?.monthKey, "2026-09", "October (6) does not fit 4; September (3) is the newest that does")
        XCTAssertEqual(offered?.includedCount, 3)
        XCTAssertEqual(offered?.deferredCount, 8)
        XCTAssertEqual(offered?.wasRequested, false)
    }

    func testOfferNeverContainsExactCopies() {
        let plan = result(
            photos("new", day: "2026-10-05", count: 2)
                + [
                    transfer("copy-a.jpg", bucket: "2026-10-05", isDuplicate: true),
                    transfer("copy-b.jpg", bucket: "2026-10-06", isDuplicate: true),
                ]
                + photos("older", day: "2026-09-01", count: 5)
        )
        let offered = TrialAuthorizationError.offeringFreeMonthBatch(
            refusal(requested: 9, remaining: 3),
            result: plan
        ).offeredBatch

        XCTAssertNotNil(offered)
        XCTAssertTrue(offered?.included.allSatisfy { !$0.isDuplicate } ?? false)
        XCTAssertEqual(offered?.monthKey, "2026-10")
        XCTAssertEqual(offered?.includedCount, 2)
    }

    func testNoOfferWhenNothingDatedAndNew() {
        let plan = result(
            photos("undated", day: "Unknown_Date", count: 4)
                + [transfer("copy.jpg", bucket: "2026-10-05", isDuplicate: true)]
        )
        let error = refusal(requested: 5, remaining: 2)

        let enriched = TrialAuthorizationError.offeringFreeMonthBatch(error, result: plan)

        XCTAssertNil(enriched.offeredBatch)
        XCTAssertEqual(enriched, error, "Without an offer the refusal is returned untouched")
    }

    func testNoOfferWhenNothingRemains() {
        XCTAssertNil(
            TrialAuthorizationError.offeringFreeMonthBatch(
                refusal(requested: 11, remaining: 0),
                result: threeMonths
            ).offeredBatch
        )
    }

    /// The same three conditions as the earliest-first offer: only a spent
    /// organize allowance, and never one that would cover the whole plan.
    func testNoOfferForOtherRefusalsOrWhenTheBatchCoversThePlan() {
        let plan = threeMonths
        for other: TrialAuthorizationRefusal in [
            .purchaseUnconfirmed(TrialRefusal(meter: .organize, requested: 11, remaining: 4)),
            .requiresUnlock,
            .allowanceSpent(TrialRefusal(meter: .dedupe, requested: 11, remaining: 4)),
        ] {
            XCTAssertNil(
                TrialAuthorizationError.offeringFreeMonthBatch(
                    TrialAuthorizationError(refusal: other),
                    result: plan
                ).offeredBatch,
                "\(other)"
            )
        }

        let oneMonth = result(photos("oct", day: "2026-10-05", count: 3))
        XCTAssertNil(
            TrialAuthorizationError.offeringFreeMonthBatch(
                refusal(requested: 3, remaining: 10),
                result: oneMonth
            ).offeredBatch,
            "A batch that covers the whole plan means size is not why this was refused"
        )
    }

    func testOfferedBatchCarriesMonthKey() {
        let offered = TrialAuthorizationError.offeringFreeMonthBatch(
            refusal(requested: 11, remaining: 2),
            result: threeMonths
        ).offeredBatch

        XCTAssertEqual(offered?.monthKey, "2026-08")
        XCTAssertEqual(offered?.dateBucketRange?.earliest, "2026-08-20")
        XCTAssertEqual(
            offered?.selection.confirmedIdentities.count,
            2,
            "The batch's selection names exactly the listed files, so what runs is what was shown"
        )
    }

    func testRefusalDoesNotChangeTheRefusalOrItsMessage() {
        let original = refusal(requested: 11, remaining: 4)

        let enriched = TrialAuthorizationError.offeringFreeMonthBatch(original, result: threeMonths)

        XCTAssertEqual(enriched.refusal, original.refusal)
        XCTAssertEqual(enriched.errorDescription, original.errorDescription)
    }

    // MARK: - Request path

    func testRequestedMonthIsProposedAsRequested() {
        let plan = threeMonths
        let proposed = TrialAuthorizationError.proposingFreeMonth(
            FreeMonthRequest(key: "2026-08", limit: 4),
            result: plan
        )

        XCTAssertEqual(proposed.offeredBatch?.monthKey, "2026-08")
        XCTAssertEqual(proposed.offeredBatch?.wasRequested, true)
        XCTAssertEqual(proposed.offeredBatch?.includedCount, 2)
        XCTAssertEqual(proposed.offeredBatch?.deferredCount, 9)
        XCTAssertEqual(
            proposed.refusal,
            .allowanceSpent(TrialRefusal(meter: .organize, requested: 11, remaining: 4)),
            "Nothing was authorized; the refusal only carries what the screen showed"
        )
    }

    func testRequestedMonthFallsBackToSuggestedWhenEmpty() {
        let proposed = TrialAuthorizationError.proposingFreeMonth(
            FreeMonthRequest(key: "2025-01", limit: 4),
            result: threeMonths
        )

        XCTAssertEqual(proposed.offeredBatch?.monthKey, "2026-09", "The suggested month: newest that fits 4")
        XCTAssertEqual(proposed.offeredBatch?.includedCount, 3)
    }

    func testRequestedMonthWithNothingToOfferCarriesNoBatch() {
        let undated = result(photos("undated", day: "Unknown_Date", count: 4))

        let proposed = TrialAuthorizationError.proposingFreeMonth(
            FreeMonthRequest(key: "2026-10", limit: 4),
            result: undated
        )

        XCTAssertNil(proposed.offeredBatch)
        XCTAssertEqual(
            proposed.refusal,
            .allowanceSpent(TrialRefusal(meter: .organize, requested: 4, remaining: 4))
        )
    }

    /// A partial month: when the month is larger than the limit the batch is
    /// whole days that fit, never more than the limit.
    func testRequestedMonthNeverExceedsTheLimit() {
        let plan = result(
            photos("a", day: "2026-10-01", count: 3)
                + photos("b", day: "2026-10-02", count: 3)
        )
        let proposed = TrialAuthorizationError.proposingFreeMonth(
            FreeMonthRequest(key: "2026-10", limit: 4),
            result: plan
        )

        XCTAssertEqual(proposed.offeredBatch?.includedCount, 3)
        XCTAssertEqual(proposed.offeredBatch?.deferredCount, 3)
    }
}
