import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// Covers what the unlock sheet offers (free-trial step 5, T13).
///
/// The cases that matter are the ones where a wrong answer either charges
/// someone twice or shows a price that is not Apple's.
final class UnlockPresentationTests: XCTestCase {
    private let product = StoreProductInfo(
        productID: "com.nishith.chronoframe.unlock",
        displayName: "Chronoframe Unlock",
        displayPrice: "£14.99"
    )

    private func model(
        refusal: TrialAuthorizationRefusal,
        product: StoreProductInfo? = nil,
        isLoadingProduct: Bool = false,
        isPurchasing: Bool = false,
        isRestoring: Bool = false
    ) -> UnlockSheetModel {
        UnlockSheetModel.make(
            refusal: refusal,
            product: product,
            isLoadingProduct: isLoadingProduct,
            isPurchasing: isPurchasing,
            isRestoring: isRestoring
        )
    }

    private func spent(remaining: Int = 0, requested: Int = 40) -> TrialAuthorizationRefusal {
        .allowanceSpent(TrialRefusal(meter: .organize, requested: requested, remaining: remaining))
    }

    // MARK: - The price is Apple's

    func testVoluntaryUnlockExplainsTheProductWithoutInventingARefusedRun() {
        let presentation = UnlockSheetModel.make(
            product: product, isLoadingProduct: false, isPurchasing: false, isRestoring: false
        )
        XCTAssertEqual(presentation.title, "Unlock Chronoframe")
        XCTAssertTrue(presentation.message.contains("lifetime"))
        XCTAssertTrue(presentation.message.contains("Reorganize"))
        XCTAssertFalse(presentation.message.contains("run"))
        XCTAssertFalse(presentation.message.contains("used up"))
        XCTAssertEqual(presentation.actions, [
            .buy(displayName: product.displayName, displayPrice: "£14.99"), .restore, .dismiss,
        ])
        XCTAssertNil(presentation.batchDetail)
    }

    func testVoluntaryUnlockDoesNotInventAPriceWhileLoadingOrUnavailable() {
        let loading = UnlockSheetModel.make(product: nil, isLoadingProduct: true, isPurchasing: false, isRestoring: false)
        XCTAssertEqual(loading.actions, [.dismiss])
        let failed = UnlockSheetModel.make(product: nil, isLoadingProduct: false, isPurchasing: false, isRestoring: false)
        XCTAssertEqual(failed.actions, [.retryProductLoad, .restore, .dismiss])
        XCTAssertTrue(failed.message.contains("check the price"))
    }

    /// The only price ever shown comes from `StoreProductInfo.displayPrice`. A
    /// hardcoded one goes stale on every storefront, currency and price change,
    /// and App Review rejects it.
    func testBuyButtonCarriesTheStoreSuppliedPrice() {
        let actions = model(refusal: spent(), product: product).actions

        XCTAssertEqual(
            actions.first,
            .buy(displayName: "Chronoframe Unlock", displayPrice: "£14.99")
        )
    }

    /// Until the product loads there is no price, so there is no Buy button.
    /// A button labelled with a guess is exactly what must never ship.
    func testNoBuyButtonUntilThePriceIsKnown() {
        let loading = model(refusal: spent(), product: nil, isLoadingProduct: true)

        XCTAssertFalse(loading.actions.contains { if case .buy = $0 { return true } else { return false } })
        XCTAssertTrue(loading.isBusy)
        XCTAssertEqual(loading.actions, [.dismiss])
    }

    /// A failed load offers Retry, and Restore for someone who already owns it
    /// and does not need the product looked up at all.
    func testFailedProductLoadOffersRetryAndRestore() {
        let failed = model(refusal: spent(), product: nil, isLoadingProduct: false)

        XCTAssertEqual(failed.actions, [.retryProductLoad, .restore, .dismiss])
        XCTAssertTrue(failed.message.contains("could not reach the App Store"), failed.message)
    }

    // MARK: - Never sell to someone who may already own it

    /// `purchaseUnconfirmed` means Chronoframe could not verify an entitlement
    /// that may well exist. Offering Buy there invites a second purchase of a
    /// non-consumable the customer might already own.
    func testUnconfirmedPurchaseOffersRestoreAndNeverBuy() {
        let unconfirmed = model(
            refusal: .purchaseUnconfirmed(TrialRefusal(meter: .organize, requested: 5, remaining: 0)),
            product: product
        )

        XCTAssertEqual(unconfirmed.actions, [.restore, .dismiss])
        XCTAssertFalse(
            unconfirmed.actions.contains { if case .buy = $0 { return true } else { return false } },
            "A customer whose purchase merely could not be confirmed must not be sold it again"
        )
        XCTAssertFalse(
            unconfirmed.message.localizedCaseInsensitiveContains("allowance"),
            unconfirmed.message
        )
    }

    /// Restore is offered wherever a purchase is, which App Review requires.
    func testRestoreIsAlwaysAvailableAlongsideBuy() {
        XCTAssertTrue(model(refusal: spent(), product: product).actions.contains(.restore))
        XCTAssertTrue(model(refusal: .requiresUnlock, product: product).actions.contains(.restore))
    }

    // MARK: - Copy

    /// A refusal does not mean the balance is zero — the policy refuses any run
    /// larger than what remains — so a customer with room for a smaller batch
    /// must not be told their allowance is gone.
    func testPartialAllowanceReportsWhatIsLeft() {
        let message = model(refusal: spent(remaining: 12, requested: 40), product: product).message

        XCTAssertTrue(message.contains("12 files left"), message)
        XCTAssertTrue(message.contains("40"), message)
        XCTAssertFalse(message.contains("used up"), message)
    }

    func testExhaustedAllowanceSaysSo() {
        let message = model(refusal: spent(remaining: 0, requested: 3), product: product).message

        XCTAssertTrue(message.contains("used up"), message)
        XCTAssertTrue(message.contains("originals were left untouched"), message)
    }

    /// One file is "1 file", not "1 files".
    func testSingularCountsAreNotPluralized() {
        let message = model(refusal: spent(remaining: 1, requested: 1), product: product).message

        XCTAssertTrue(message.contains("1 file left"), message)
        XCTAssertFalse(message.contains("1 files"), message)
    }

    /// Reorganize is unlock-only, so its copy must not mention an allowance it
    /// never consumed.
    func testRequiresUnlockCopyDoesNotMentionAnAllowance() {
        let model = model(refusal: .requiresUnlock, product: product)

        XCTAssertTrue(model.message.contains("once Chronoframe is unlocked"), model.message)
        XCTAssertFalse(model.message.localizedCaseInsensitiveContains("allowance"), model.message)
    }

    /// A dedupe refusal talks about the Trash, not about copies.
    func testDedupeRefusalCopyDescribesTheTrash() {
        let message = model(
            refusal: .allowanceSpent(TrialRefusal(meter: .dedupe, requested: 9, remaining: 0)),
            product: product
        ).message

        XCTAssertTrue(message.contains("Nothing was moved to the Trash."), message)
        XCTAssertFalse(message.localizedCaseInsensitiveContains("copied"), message)
    }

    /// CR #307: the unlock the person asked for (preview or finished-copy card) refused
    /// nothing, and from the finished card files were just copied.
    func testRequestedUnlockNeverSaysNothingWasCopied() {
        for remaining in [0, 120] {
            let requestedModel = UnlockSheetModel.make(
                refusal: spent(remaining: remaining, requested: 6_000),
                wasRequested: true,
                product: product,
                isLoadingProduct: false,
                isPurchasing: false,
                isRestoring: false
            )
            XCTAssertFalse(requestedModel.message.contains("Nothing was copied"), requestedModel.message)
            XCTAssertFalse(requestedModel.message.contains("this run would"), requestedModel.message)
            XCTAssertTrue(requestedModel.message.contains("6,000 files still waiting"), requestedModel.message)
            XCTAssertEqual(requestedModel.message.contains("120 files left"), remaining == 120, requestedModel.message)

            // The refused path keeps its wording.
            let refusedModel = model(refusal: spent(remaining: remaining, requested: 6_000), product: product)
            XCTAssertTrue(refusedModel.message.contains("Nothing was copied and your originals were left untouched."), refusedModel.message)
        }
    }

    func testRequestedUnlockSingularFileAndDedupeKeepTheirOwnWording() {
        let single = UnlockSheetModel.make(
            refusal: spent(remaining: 0, requested: 1),
            wasRequested: true,
            product: product, isLoadingProduct: false, isPurchasing: false, isRestoring: false
        )
        XCTAssertTrue(single.message.contains("the 1 file still waiting"), single.message)

        let dedupe = UnlockSheetModel.make(
            refusal: .allowanceSpent(TrialRefusal(meter: .dedupe, requested: 9, remaining: 0)),
            wasRequested: true,
            product: product, isLoadingProduct: false, isPurchasing: false, isRestoring: false
        )
        XCTAssertTrue(dedupe.message.contains("Nothing was moved to the Trash."), dedupe.message)
    }

    // MARK: - The title names the outcome (FRX C-06)

    func testAllowanceSpentOrganizeTitleNamesFileCount() {
        XCTAssertEqual(model(refusal: spent(remaining: 0, requested: 40), product: product).title, "Organize all 40 files")
        XCTAssertEqual(model(refusal: spent(remaining: 12, requested: 1), product: product).title, "Organize all 1 file")
        XCTAssertEqual(
            model(refusal: spent(remaining: 0, requested: 12_345), product: product).title,
            "Organize all \(12_345.formatted()) files",
            "Numbers are formatted for the reader"
        )
        // The other titles are unchanged.
        XCTAssertEqual(model(refusal: .requiresUnlock, product: product).title, "Unlock Chronoframe")
        XCTAssertEqual(
            model(refusal: .purchaseUnconfirmed(TrialRefusal(meter: .organize, requested: 5, remaining: 0)), product: product).title,
            "Purchase Not Confirmed"
        )
    }

    func testAllowanceSpentDedupeTitleNamesDuplicateCount() {
        let dedupe = { (requested: Int) in
            self.model(
                refusal: .allowanceSpent(TrialRefusal(meter: .dedupe, requested: requested, remaining: 0)),
                product: self.product
            ).title
        }

        XCTAssertEqual(dedupe(25), "Remove all 25 duplicates")
        XCTAssertEqual(dedupe(1), "Remove all 1 duplicate")
    }

    func testPurchaseTermsLineForAllowanceSpentAndRequiresUnlock() {
        let line = "One-time purchase with Family Sharing. No subscription."

        XCTAssertEqual(model(refusal: spent(), product: product).purchaseTermsLine, line)
        XCTAssertEqual(model(refusal: spent(), product: nil, isLoadingProduct: true).purchaseTermsLine, line)
        XCTAssertEqual(model(refusal: spent(), product: nil).purchaseTermsLine, line)
        XCTAssertEqual(model(refusal: .requiresUnlock, product: product).purchaseTermsLine, line)
    }

    /// Someone whose purchase could not be confirmed may already own it, so the
    /// sheet does not describe a purchase to them. The voluntary sheet's message
    /// already says it.
    func testNoPurchaseTermsLineForUnconfirmedPurchaseOrVoluntaryUnlock() {
        let unconfirmed = model(
            refusal: .purchaseUnconfirmed(TrialRefusal(meter: .organize, requested: 5, remaining: 0)),
            product: product
        )
        XCTAssertNil(unconfirmed.purchaseTermsLine)

        let voluntary = UnlockSheetModel.make(
            product: product, isLoadingProduct: false, isPurchasing: false, isRestoring: false
        )
        XCTAssertNil(voluntary.purchaseTermsLine)
    }

    // MARK: - The person asked for the free month (FRX C-06)

    private func requestedMonthBatch(included: Int = 3, deferred: Int = 897) -> FreeTestBatch {
        let transfers = (0..<included).map {
            PlannedTransfer(
                sourcePath: "/Volumes/Card/file-\($0).jpg",
                destinationPath: "/Volumes/Archive/2026-10-05/file-\($0).jpg",
                identity: FileIdentity(size: Int64($0 + 1), digest: "digest-\($0)"),
                dateBucket: "2026-10-05",
                isDuplicate: false
            )
        }
        return FreeTestBatch(included: transfers, deferredCount: deferred, monthKey: "2026-10", wasRequested: true)
    }

    private func requestedModel(
        product: StoreProductInfo? = nil,
        isLoadingProduct: Bool = false,
        batch: FreeTestBatch? = nil
    ) -> UnlockSheetModel {
        UnlockSheetModel.make(
            refusal: spent(remaining: 4, requested: 900),
            product: product,
            isLoadingProduct: isLoadingProduct,
            isPurchasing: false,
            isRestoring: false,
            offeredBatch: batch ?? requestedMonthBatch()
        )
    }

    func testRequestedMonthTitleAndMessage() {
        let requested = requestedModel(product: product)

        XCTAssertEqual(requested.title, "Copy October 2026 free")
        XCTAssertEqual(
            requested.message,
            "These 3 new photos and videos will be copied into your library. Nothing else is copied, and your originals are not changed."
        )
        XCTAssertEqual(requested.purchaseTermsLine, "One-time purchase with Family Sharing. No subscription.")

        // A suggested month (not requested) keeps the refusal's own title and message.
        var suggestedBatch = requestedMonthBatch()
        suggestedBatch = FreeTestBatch(
            included: suggestedBatch.included,
            deferredCount: suggestedBatch.deferredCount,
            monthKey: "2026-10",
            wasRequested: false
        )
        let suggested = requestedModel(product: product, batch: suggestedBatch)
        XCTAssertEqual(suggested.title, "Organize all 900 files")
        XCTAssertTrue(suggested.message.contains("4 files left"), suggested.message)

        // A single file reads as one.
        let one = requestedModel(product: product, batch: requestedMonthBatch(included: 1, deferred: 5))
        XCTAssertFalse(one.message.contains("1 new photos"), one.message)
        XCTAssertTrue(one.message.contains("1 new photo or video"), one.message)
    }

    /// The plan can shrink between the preview and the request, so the month
    /// the person asked for may be the whole plan. That is still their free
    /// copy to confirm; only an offer nobody asked for is withheld.
    func testRequestedMonthThatCoversTheWholePlanIsStillOffered() {
        let wholePlan = requestedMonthBatch(included: 3, deferred: 0)
        let requested = requestedModel(product: product, batch: wholePlan)

        XCTAssertEqual(requested.title, "Copy October 2026 free")
        XCTAssertEqual(requested.actions.first, .runFreeTestBatch(fileCount: 3, deferredCount: 0))
        XCTAssertNil(requested.batchDetail, "nothing is left for later, so the detail line has nothing to say")

        let notRequested = requestedModel(
            product: product,
            batch: FreeTestBatch(included: wholePlan.included, deferredCount: 0, monthKey: "2026-10")
        )
        XCTAssertFalse(notRequested.actions.contains { action in
            if case .runFreeTestBatch = action { return true }
            return false
        })
    }

    func testRequestedMonthPutsFreeCopyFirst() {
        let requested = requestedModel(product: product)
        XCTAssertEqual(
            requested.actions,
            [
                .runFreeTestBatch(fileCount: 3, deferredCount: 897),
                .buy(displayName: product.displayName, displayPrice: "£14.99"),
                .restore,
                .dismiss,
            ]
        )

        let loading = requestedModel(product: nil, isLoadingProduct: true)
        XCTAssertEqual(loading.actions, [.runFreeTestBatch(fileCount: 3, deferredCount: 897), .dismiss])

        let failed = requestedModel(product: nil)
        XCTAssertEqual(
            failed.actions,
            [.runFreeTestBatch(fileCount: 3, deferredCount: 897), .retryProductLoad, .restore, .dismiss]
        )

        // Not requested: the order shipped in T15 is unchanged.
        let notRequested = requestedModel(
            product: product,
            batch: FreeTestBatch(included: requestedMonthBatch().included, deferredCount: 897, monthKey: "2026-10")
        )
        XCTAssertEqual(
            notRequested.actions,
            [
                .buy(displayName: product.displayName, displayPrice: "£14.99"),
                .restore,
                .runFreeTestBatch(fileCount: 3, deferredCount: 897),
                .dismiss,
            ]
        )
    }

    // MARK: - Free removal batch on a dedupe refusal (FRX C-13)

    private func dedupeSpent(requested: Int = 40, remaining: Int = 3) -> TrialAuthorizationRefusal {
        .allowanceSpent(TrialRefusal(meter: .dedupe, requested: requested, remaining: remaining))
    }

    func testDedupeRefusalOffersFreeBatchAction() {
        let offered = UnlockSheetModel.make(
            refusal: dedupeSpent(),
            product: product,
            isLoadingProduct: false,
            isPurchasing: false,
            isRestoring: false,
            offeredDedupeBatch: (fileCount: 3, deferredCount: 37)
        )
        // Where the organize batch action sits: below unlock and restore, above dismiss.
        XCTAssertEqual(offered.actions, [
            .buy(displayName: product.displayName, displayPrice: "£14.99"),
            .restore,
            .runFreeDedupeBatch(fileCount: 3, deferredCount: 37),
            .dismiss,
        ])
        XCTAssertEqual(offered.batchDetail, "Moves 3 files from whole groups to the Trash now and leaves 37 for later.")
        XCTAssertTrue(offered.isBatchEnabled)

        let single = UnlockSheetModel.make(
            refusal: dedupeSpent(),
            product: product,
            isLoadingProduct: false,
            isPurchasing: false,
            isRestoring: false,
            offeredDedupeBatch: (fileCount: 1, deferredCount: 1_200)
        )
        XCTAssertEqual(single.batchDetail, "Moves 1 file from whole groups to the Trash now and leaves \(1_200.formatted()) for later.")

        // While the price loads the free step still stands; a purchase in flight disables it.
        let loading = UnlockSheetModel.make(
            refusal: dedupeSpent(),
            product: nil,
            isLoadingProduct: true,
            isPurchasing: false,
            isRestoring: false,
            offeredDedupeBatch: (fileCount: 3, deferredCount: 37)
        )
        XCTAssertEqual(loading.actions, [.runFreeDedupeBatch(fileCount: 3, deferredCount: 37), .dismiss])
        let purchasing = UnlockSheetModel.make(
            refusal: dedupeSpent(),
            product: product,
            isLoadingProduct: false,
            isPurchasing: true,
            isRestoring: false,
            offeredDedupeBatch: (fileCount: 3, deferredCount: 37)
        )
        XCTAssertFalse(purchasing.isBatchEnabled)

        // A dedupe batch is only ever offered against a spent dedupe allowance.
        let organizeRefusal = UnlockSheetModel.make(
            refusal: spent(remaining: 3),
            product: product,
            isLoadingProduct: false,
            isPurchasing: false,
            isRestoring: false,
            offeredDedupeBatch: (fileCount: 3, deferredCount: 37)
        )
        XCTAssertFalse(organizeRefusal.actions.contains(.runFreeDedupeBatch(fileCount: 3, deferredCount: 37)))
        let unconfirmed = UnlockSheetModel.make(
            refusal: .purchaseUnconfirmed(TrialRefusal(meter: .dedupe, requested: 4, remaining: 2)),
            product: product,
            isLoadingProduct: false,
            isPurchasing: false,
            isRestoring: false,
            offeredDedupeBatch: (fileCount: 3, deferredCount: 37)
        )
        XCTAssertEqual(unconfirmed.actions, [.restore, .dismiss])
        let nothingToRun = UnlockSheetModel.make(
            refusal: dedupeSpent(),
            product: product,
            isLoadingProduct: false,
            isPurchasing: false,
            isRestoring: false,
            offeredDedupeBatch: (fileCount: 0, deferredCount: 37)
        )
        XCTAssertNil(nothingToRun.batchDetail)
    }

    func testNoDedupeBatchActionWithoutOffer() {
        let withoutOffer = UnlockSheetModel.make(
            refusal: dedupeSpent(),
            product: product,
            isLoadingProduct: false,
            isPurchasing: false,
            isRestoring: false
        )
        XCTAssertEqual(withoutOffer.actions, [
            .buy(displayName: product.displayName, displayPrice: "£14.99"), .restore, .dismiss,
        ])
        XCTAssertNil(withoutOffer.batchDetail)
        XCTAssertEqual(withoutOffer.title, "Remove all 40 duplicates")
    }

    // MARK: - Busy

    /// While StoreKit is working the view disables its buttons from this flag
    /// rather than inventing its own notion of busy.
    func testBusyWhilePurchasingOrRestoring() {
        XCTAssertTrue(model(refusal: spent(), product: product, isPurchasing: true).isBusy)
        XCTAssertTrue(model(refusal: spent(), product: product, isRestoring: true).isBusy)
        XCTAssertFalse(model(refusal: spent(), product: product).isBusy)
    }

    // MARK: - The Return key

    private func dedupeModel(
        product: StoreProductInfo?,
        isLoadingProduct: Bool = false,
        isPurchasing: Bool = false
    ) -> UnlockSheetModel {
        UnlockSheetModel.make(
            refusal: dedupeSpent(),
            product: product,
            isLoadingProduct: isLoadingProduct,
            isPurchasing: isPurchasing,
            isRestoring: false,
            offeredDedupeBatch: (fileCount: 3, deferredCount: 37)
        )
    }

    /// Return must do what the sheet leads with. A free copy on offer is that;
    /// Return opening the StoreKit prompt instead is an App Review risk.
    func testReturnTakesTheFreeMonthCopyNotTheBuy() {
        let requested = requestedModel(product: product)
        XCTAssertEqual(requested.defaultAction, .runFreeTestBatch(fileCount: 3, deferredCount: 897))

        // A suggested (not requested) batch is still the free action on screen.
        let suggested = requestedModel(
            product: product,
            batch: FreeTestBatch(included: requestedMonthBatch().included, deferredCount: 897, monthKey: "2026-10")
        )
        XCTAssertEqual(suggested.defaultAction, .runFreeTestBatch(fileCount: 3, deferredCount: 897))

        // While the price loads, or when it failed, the free copy is still the default.
        XCTAssertEqual(
            requestedModel(product: nil, isLoadingProduct: true).defaultAction,
            .runFreeTestBatch(fileCount: 3, deferredCount: 897)
        )
        XCTAssertEqual(
            requestedModel(product: nil).defaultAction,
            .runFreeTestBatch(fileCount: 3, deferredCount: 897)
        )
    }

    func testReturnTakesTheFreeDedupeBatchNotTheBuy() {
        XCTAssertEqual(
            dedupeModel(product: product).defaultAction,
            .runFreeDedupeBatch(fileCount: 3, deferredCount: 37)
        )
        XCTAssertEqual(
            dedupeModel(product: nil, isLoadingProduct: true).defaultAction,
            .runFreeDedupeBatch(fileCount: 3, deferredCount: 37)
        )
    }

    func testReturnBuysOnlyWhenNoFreeActionIsOffered() {
        let buy = UnlockSheetAction.buy(displayName: product.displayName, displayPrice: "£14.99")
        XCTAssertEqual(model(refusal: spent(), product: product).defaultAction, buy)
        XCTAssertEqual(
            UnlockSheetModel.make(
                product: product, isLoadingProduct: false, isPurchasing: false, isRestoring: false
            ).defaultAction,
            buy
        )
    }

    /// Nothing the sheet has no business defaulting gets a default: Restore,
    /// Try Again and Not Now are never what Return should press.
    func testReturnNeverDefaultsToRestoreRetryOrDismiss() {
        XCTAssertNil(model(refusal: .purchaseUnconfirmed(TrialRefusal(meter: .organize, requested: 1, remaining: 0)),
                           product: product).defaultAction)
        XCTAssertNil(model(refusal: spent(), product: nil).defaultAction, "load failed: Try Again is not the default")
        XCTAssertNil(model(refusal: spent(), product: nil, isLoadingProduct: true).defaultAction)
    }

    /// Busy changes what is disabled, not which action leads: the default stays
    /// where it is and the view disables it, so Return cannot fire mid-purchase.
    func testBusyDoesNotMoveTheDefault() {
        let buy = UnlockSheetAction.buy(displayName: product.displayName, displayPrice: "£14.99")
        let buying = model(refusal: spent(), product: product, isPurchasing: true)
        XCTAssertEqual(buying.defaultAction, buy)
        XCTAssertTrue(buying.isBusy)

        let dedupeBusy = dedupeModel(product: product, isPurchasing: true)
        XCTAssertEqual(dedupeBusy.defaultAction, .runFreeDedupeBatch(fileCount: 3, deferredCount: 37))
        XCTAssertTrue(dedupeBusy.isBusy)
        XCTAssertFalse(dedupeBusy.isBatchEnabled)
    }

    /// The default is always one of the sheet's own actions, so exactly one
    /// button can carry it.
    func testTheDefaultIsAlwaysOneOfTheOfferedActionsAndOnlyOne() {
        let models = [
            requestedModel(product: product),
            requestedModel(product: nil),
            dedupeModel(product: product),
            model(refusal: spent(), product: product),
            model(refusal: spent(), product: nil),
        ]
        for model in models {
            guard let action = model.defaultAction else { continue }
            XCTAssertEqual(model.actions.filter { $0 == action }.count, 1, "\(model.actions)")
        }
    }
}
