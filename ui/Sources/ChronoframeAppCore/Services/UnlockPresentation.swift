#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

// MARK: - What the unlock sheet offers (free-trial step 5, T13)
//
// The decision of what to show is a pure function of the refusal, the loaded
// product, and whether a purchase or restore is already running. Keeping it out
// of the SwiftUI view is what makes it testable — the coverage gate does not
// meaningfully reach view bodies, and the rules here are the ones that decide
// whether a customer is asked to pay twice.

/// A button the unlock sheet can offer.
public enum UnlockSheetAction: Equatable, Sendable {
    /// Buy the unlock. Carries Apple's localized price string, which is the
    /// ONLY price the sheet ever shows — a hardcoded one goes stale on every
    /// storefront, currency, and price change, and App Review rejects it.
    case buy(displayName: String, displayPrice: String)
    /// Try loading the product again. Offered only when the load failed.
    case retryProductLoad
    /// Restore Purchases. App Review requires this wherever a purchase is
    /// offered, and it is the primary action for someone who has already paid.
    case restore
    /// Run only what the remaining allowance covers, instead of unlocking
    /// (free-trial step 5, T15). Carries the counts so the button can name
    /// them; the sheet also shows the exact files before this runs anything.
    case runFreeTestBatch(fileCount: Int, deferredCount: Int)
    /// Move only whole duplicate groups the remaining allowance covers, instead of
    /// unlocking (FRX C-13). The review screen shows its usual confirmation first.
    case runFreeDedupeBatch(fileCount: Int, deferredCount: Int)
    case dismiss
}

public struct UnlockSheetModel: Equatable, Sendable {
    public let title: String
    public let message: String
    public let actions: [UnlockSheetAction]
    /// True while StoreKit is working, so the view can disable its buttons
    /// without inventing its own notion of "busy".
    public let isBusy: Bool
    /// One line describing the smaller run on offer, when there is one (T15).
    ///
    /// The sheet lists the files themselves alongside this. Naming the span
    /// matters because a count alone does not tell someone *which* of their
    /// photos a test batch would copy.
    public let batchDetail: String?
    /// Whether the batch action can be pressed.
    ///
    /// Separate from `isBusy` on purpose. `isBusy` is also true while the price
    /// is loading, and gating the batch on that would disable the one free
    /// action for as long as a price lookup takes — indefinitely, if it stalls.
    /// Only an in-flight purchase or restore blocks it, because starting a run
    /// underneath either of those is a race.
    public let isBatchEnabled: Bool
    /// The terms of the purchase in one line, shown under the message when the
    /// sheet asks someone to buy (FRX C-06).
    ///
    /// Nil where it would be wrong or redundant: `purchaseUnconfirmed` may
    /// already own the unlock, and the voluntary sheet's message says it.
    public let purchaseTermsLine: String?

    public init(
        title: String,
        message: String,
        actions: [UnlockSheetAction],
        isBusy: Bool,
        batchDetail: String? = nil,
        isBatchEnabled: Bool = true,
        purchaseTermsLine: String? = nil
    ) {
        self.title = title
        self.message = message
        self.actions = actions
        self.isBusy = isBusy
        self.batchDetail = batchDetail
        self.isBatchEnabled = isBatchEnabled
        self.purchaseTermsLine = purchaseTermsLine
    }

    /// The action the Return key presses: the one the sheet leads with.
    ///
    /// A free copy or free removal on offer is that action, wherever it sits in
    /// `actions` — the view draws it above the button row. Return must never
    /// open the purchase prompt when the sheet is offering something free first.
    /// Buy is the default only when it is the lead action. Restore, Try Again
    /// and Not Now are never the default. Busy does not change this: the view
    /// disables the default along with its other buttons.
    public var defaultAction: UnlockSheetAction? {
        actions.first {
            switch $0 {
            case .runFreeTestBatch, .runFreeDedupeBatch: return true
            default: return false
            }
        } ?? actions.first {
            if case .buy = $0 { return true }
            return false
        }
    }

    /// Build the sheet's contents.
    ///
    /// - Parameters:
    ///   - refusal: nil for a voluntary License purchase; otherwise why the run
    ///     was refused. This decides the copy and actions: a purchase that could not be CONFIRMED
    ///     must not be invited to buy again — they may already own it — so that
    ///     case leads with Restore.
    ///   - wasRequested: the person opened the sheet themselves (Unlock to Copy
    ///     Everything / the Rest), so no run was refused and the copy must not
    ///     say one was.
    ///   - product: nil means the product has not loaded, or could not be.
    ///   - isLoadingProduct: distinguishes "still loading" from "load failed",
    ///     which is the difference between a spinner and a Retry button.
    ///   - offeredBatch: a smaller run the remaining allowance covers, when the
    ///     engine could honestly propose one.
    ///   - offeredDedupeBatch: the free removal of whole duplicate groups, offered
    ///     only against a spent dedupe allowance (FRX C-13).
    public static func make(
        refusal: TrialAuthorizationRefusal? = nil,
        wasRequested: Bool = false,
        product: StoreProductInfo?,
        isLoadingProduct: Bool,
        isPurchasing: Bool,
        isRestoring: Bool,
        offeredBatch: FreeTestBatch? = nil,
        offeredDedupeBatch: (fileCount: Int, deferredCount: Int)? = nil
    ) -> UnlockSheetModel {
        let busy = isPurchasing || isRestoring
        let batch = Self.offerableBatch(offeredBatch, refusal: refusal)
        // The person pressed "copy this month free": the sheet is about that
        // copy, so it says so and offers it first (FRX C-06).
        let requestedMonth: (batch: FreeTestBatch, key: String)? = batch.flatMap { batch in
            guard batch.wasRequested, let key = batch.monthKey else { return nil }
            return (batch, key)
        }
        let title = requestedMonth.map { Self.requestedMonthTitle(monthKey: $0.key) }
            ?? Self.title(for: refusal)
        let message = requestedMonth.map { Self.requestedMonthMessage(includedCount: $0.batch.includedCount) }
            ?? Self.message(for: refusal, wasRequested: wasRequested)
        let dedupeBatch = Self.offerableDedupeBatch(offeredDedupeBatch, refusal: refusal)
        let batchAction: [UnlockSheetAction] = batch.map {
            [.runFreeTestBatch(fileCount: $0.includedCount, deferredCount: $0.deferredCount)]
        } ?? dedupeBatch.map {
            [.runFreeDedupeBatch(fileCount: $0.fileCount, deferredCount: $0.deferredCount)]
        } ?? []
        let leadingBatchAction = requestedMonth == nil ? [] : batchAction
        let trailingBatchAction = requestedMonth == nil ? batchAction : []
        let batchDetail = batch.flatMap { $0.coversWholePlan ? nil : Self.batchDetail($0) }
            ?? dedupeBatch.map(Self.dedupeBatchDetail)
        let purchaseTermsLine = Self.purchaseTermsLine(for: refusal)

        // Never offer a purchase this customer may not need. `purchaseUnconfirmed`
        // means Chronoframe could not verify an entitlement that may well exist,
        // so the honest move is to re-check rather than to sell.
        if case .purchaseUnconfirmed = refusal {
            return UnlockSheetModel(
                title: title,
                message: message,
                actions: [.restore, .dismiss],
                isBusy: busy
            )
        }

        if let product {
            return UnlockSheetModel(
                title: title,
                message: message,
                actions: leadingBatchAction + [
                    .buy(displayName: product.displayName, displayPrice: product.displayPrice),
                    .restore,
                ] + trailingBatchAction + [.dismiss],
                isBusy: busy,
                batchDetail: batchDetail,
                isBatchEnabled: !busy,
                purchaseTermsLine: purchaseTermsLine
            )
        }

        if isLoadingProduct {
            // No Buy button yet — there is no price to put on it, and a button
            // labelled with a guess is exactly what must never ship.
            //
            // The batch still stands: it costs nothing, needs no price, and is
            // the one thing a customer can do while the store is still loading.
            return UnlockSheetModel(
                title: title,
                message: message,
                actions: batchAction + [.dismiss],
                isBusy: true,
                batchDetail: batchDetail,
                // Not `!isBusy`: the spinner is for the price lookup, and the
                // batch does not need a price.
                isBatchEnabled: !busy,
                purchaseTermsLine: purchaseTermsLine
            )
        }

        // The product could not be loaded. Retry, and Restore for the customer
        // who already owns it and does not need the product at all.
        return UnlockSheetModel(
            title: title,
            message: requestedMonth != nil
                ? message
                : CoreL10n.text("Chronoframe could not reach the App Store to check the price. Check your internet connection and try again."),
            actions: leadingBatchAction + [.retryProductLoad, .restore] + trailingBatchAction + [.dismiss],
            isBusy: busy,
            batchDetail: batchDetail,
            isBatchEnabled: !busy,
            purchaseTermsLine: purchaseTermsLine
        )
    }

    /// A batch is only offerable against a genuinely spent allowance.
    ///
    /// The engine already withholds one from `purchaseUnconfirmed`, but this
    /// sheet must not be the only thing standing between that customer and an
    /// offer of a free sample of what they may already have bought. Two
    /// independent checks, because one of them is a UI detail and the other is
    /// a policy.
    private static func offerableBatch(
        _ batch: FreeTestBatch?,
        refusal: TrialAuthorizationRefusal?
    ) -> FreeTestBatch? {
        guard case .allowanceSpent = refusal,
              let batch,
              !batch.included.isEmpty else { return nil }
        // A batch nobody asked for that covers the whole plan is not a
        // smaller run. A month the person asked for is theirs to confirm
        // even when the plan has shrunk to exactly that month.
        guard batch.wasRequested || !batch.coversWholePlan else { return nil }
        return batch
    }

    /// The dedupe batch is only offerable against a spent dedupe allowance, and only
    /// when it removes something. An organize refusal never carries one.
    private static func offerableDedupeBatch(
        _ batch: (fileCount: Int, deferredCount: Int)?,
        refusal: TrialAuthorizationRefusal?
    ) -> (fileCount: Int, deferredCount: Int)? {
        guard case let .allowanceSpent(details) = refusal,
              details.meter == .dedupe,
              let batch,
              batch.fileCount > 0 else { return nil }
        return batch
    }

    private static func dedupeBatchDetail(_ batch: (fileCount: Int, deferredCount: Int)) -> String {
        let files = CoreL10n.files(batch.fileCount)
        return CoreL10n.text("Moves \(files) from whole groups to the Trash now and leaves \(batch.deferredCount.formatted()) for later.")
    }

    private static func batchDetail(_ batch: FreeTestBatch) -> String {
        let files = CoreL10n.files(batch.includedCount)
        if let monthKey = batch.monthKey {
            let month = Self.monthYearName(forKey: monthKey)
            return CoreL10n.text("Copies \(month) now, \(files), and leaves \(batch.deferredCount.formatted()) for later.")
        }
        guard let range = batch.dateBucketRange else {
            return CoreL10n.text("Copies \(files) now and leaves \(batch.deferredCount) for later.")
        }
        let span = range.earliest == range.latest
            ? range.earliest
            : CoreL10n.text("\(range.earliest) to \(range.latest)")
        return CoreL10n.text("Copies the earliest \(files), \(span), and leaves \(batch.deferredCount) for later.")
    }

    private static func title(for refusal: TrialAuthorizationRefusal?) -> String {
        switch refusal {
        case nil:
            return CoreL10n.text("Unlock Chronoframe")
        case let .allowanceSpent(details):
            return Self.allowanceSpentTitle(details)
        case .purchaseUnconfirmed:
            return CoreL10n.text("Purchase Not Confirmed")
        case .requiresUnlock:
            return CoreL10n.text("Unlock Chronoframe")
        }
    }

    /// Names the outcome the purchase buys, so the sheet's title says what
    /// pressing Buy gets (FRX C-06). Plural follows `CoreL10n.files` and
    /// `CoreL10n.duplicates`.
    private static func allowanceSpentTitle(_ refusal: TrialRefusal) -> String {
        let count = refusal.requested.formatted()
        switch refusal.meter {
        case .organize:
            return refusal.requested == 1
                ? CoreL10n.text("Organize all \(count) file")
                : CoreL10n.text("Organize all \(count) files")
        case .dedupe:
            return refusal.requested == 1
                ? CoreL10n.text("Remove all \(count) duplicate")
                : CoreL10n.text("Remove all \(count) duplicates")
        }
    }

    private static func purchaseTermsLine(for refusal: TrialAuthorizationRefusal?) -> String? {
        switch refusal {
        case .allowanceSpent, .requiresUnlock:
            return CoreL10n.text("One-time purchase with Family Sharing. No subscription.")
        case .purchaseUnconfirmed, nil:
            return nil
        }
    }

    private static func requestedMonthTitle(monthKey: String) -> String {
        let month = Self.monthYearName(forKey: monthKey)
        return CoreL10n.text("Copy \(month) free")
    }

    private static func requestedMonthMessage(includedCount: Int) -> String {
        let count = includedCount.formatted()
        return includedCount == 1
            ? CoreL10n.text("This \(count) new photo or video will be copied into your library. Nothing else is copied, and your originals are not changed.")
            : CoreL10n.text("These \(count) new photos and videos will be copied into your library. Nothing else is copied, and your originals are not changed.")
    }

    /// `"2026-10"` as "October 2026" in the current locale. A key that is not
    /// `yyyy-MM` is shown as it is rather than guessed at.
    private static func monthYearName(forKey key: String) -> String {
        let parts = key.split(separator: "-")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        guard parts.count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: 1))
        else { return key }

        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        return formatter.string(from: date)
    }

    private static func message(for refusal: TrialAuthorizationRefusal?, wasRequested: Bool) -> String {
        switch refusal {
        case nil:
            return CoreL10n.text("A one-time lifetime unlock removes the organizing and duplicate cleanup limits and includes Reorganize, with Family Sharing. No subscription.")
        case let .allowanceSpent(details):
            return wasRequested && details.meter == .organize
                ? Self.requestedAllowanceMessage(details)
                : Self.allowanceMessage(details)
        case .purchaseUnconfirmed:
            return CoreL10n.text("Chronoframe could not confirm your purchase, so this run did not start. Restoring purchases usually fixes it. Nothing was changed.")
        case .requiresUnlock:
            return CoreL10n.text("Reorganize is available once Chronoframe is unlocked. Nothing was changed.")
        }
    }

    /// The sheet for an unlock the person asked for. Nothing was refused, and from
    /// the finished-copy card files were just copied, so this never says "Nothing
    /// was copied".
    private static func requestedAllowanceMessage(_ refusal: TrialRefusal) -> String {
        let requestedItems = CoreL10n.files(refusal.requested)
        if refusal.remaining == 0 {
            return CoreL10n.text("Your free allowance is used up. Unlock Chronoframe to copy the \(requestedItems) still waiting.")
        }
        let remainingItems = CoreL10n.files(refusal.remaining)
        return CoreL10n.text("Your free allowance has \(remainingItems) left. Unlock Chronoframe to copy the \(requestedItems) still waiting.")
    }

    /// Says how much allowance is actually left.
    ///
    /// A refusal does not mean the balance is zero — the policy refuses whenever
    /// the run is larger than what remains — so a customer with room for a
    /// smaller batch must not be told their allowance is gone.
    private static func allowanceMessage(_ refusal: TrialRefusal) -> String {
        let remainingItems = refusal.meter == .organize
            ? CoreL10n.files(refusal.remaining) : CoreL10n.duplicates(refusal.remaining)
        let requestedItems = refusal.meter == .organize
            ? CoreL10n.files(refusal.requested) : CoreL10n.duplicates(refusal.requested)
        let verb = refusal.meter == .organize ? CoreL10n.text("copy") : CoreL10n.text("remove")
        let nothingHappened = refusal.meter == .organize
            ? CoreL10n.text("Nothing was copied and your originals were left untouched.")
            : CoreL10n.text("Nothing was moved to the Trash.")

        if refusal.remaining == 0 {
            return CoreL10n.text("Your free allowance is used up, and this run would \(verb) \(requestedItems). \(nothingHappened)")
        }
        return CoreL10n.text("Your free allowance has \(remainingItems) left, and this run would \(verb) \(refusal.requested). \(nothingHappened)")
    }
}
