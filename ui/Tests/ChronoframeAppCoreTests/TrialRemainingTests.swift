import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// The one number the preview and the sheet quote for "what is left" (FRX C-06).
///
/// Absent for anyone who paid or whose allowance is not known, because a number
/// the app does not actually have must never be shown.
final class TrialRemainingTests: XCTestCase {
    private let caps = TrialAllowanceCaps(organizeFiles: 500, dedupeFiles: 100)

    private func status(
        _ entitlement: EntitlementState,
        organizeUsed: Int = 0,
        dedupeUsed: Int = 0
    ) -> TrialStatus {
        TrialStatus(
            entitlement: entitlement,
            allowance: .remaining(
                TrialBalance(
                    caps: caps,
                    usage: TrialUsage(organizeUsed: organizeUsed, dedupeUsed: dedupeUsed)
                )
            )
        )
    }

    func testNilWhenNotAppStoreChannel() {
        XCTAssertNil(
            TrialRemaining.value(status: status(.locked), meter: .organize, isAppStoreChannel: false),
            "The Developer ID build is unrestricted; a remaining count would describe a limit that does not exist"
        )
    }

    func testNilWhenUnlocked() {
        XCTAssertNil(
            TrialRemaining.value(
                status: status(.unlocked(reason: .inAppPurchase)),
                meter: .organize,
                isAppStoreChannel: true
            )
        )
        XCTAssertNil(
            TrialRemaining.value(
                status: TrialStatus(entitlement: .unlocked(reason: .legacyPurchase), allowance: .unlimited),
                meter: .dedupe,
                isAppStoreChannel: true
            )
        )
    }

    func testNilWhenUnknownOrLoading() {
        XCTAssertNil(TrialRemaining.value(status: .loading, meter: .organize, isAppStoreChannel: true))
        XCTAssertNil(
            TrialRemaining.value(
                status: TrialStatus(entitlement: .locked, allowance: .unknown),
                meter: .organize,
                isAppStoreChannel: true
            )
        )
        XCTAssertNil(
            TrialRemaining.value(
                status: TrialStatus(entitlement: .locked, allowance: .unavailable),
                meter: .organize,
                isAppStoreChannel: true
            ),
            "An unreadable ledger reports zero to the gate, but must not be quoted as a number"
        )
    }

    /// A purchase that could not be confirmed is metered like the trial, but
    /// its balance is never quoted: the screens that read this value offer a
    /// purchase, and this customer may already have paid.
    func testNilWhenThePurchaseCouldNotBeConfirmed() {
        for entitlement in [EntitlementState.verificationUnavailable, .unverified] {
            for used in [0, 120, 500] {
                XCTAssertNil(
                    TrialRemaining.value(
                        status: status(entitlement, organizeUsed: used),
                        meter: .organize,
                        isAppStoreChannel: true
                    ),
                    "\(entitlement), \(used) used"
                )
            }
        }
    }

    func testRemainingForEachMeter() {
        let locked = status(.locked, organizeUsed: 120, dedupeUsed: 4)

        XCTAssertEqual(TrialRemaining.value(status: locked, meter: .organize, isAppStoreChannel: true), 380)
        XCTAssertEqual(TrialRemaining.value(status: locked, meter: .dedupe, isAppStoreChannel: true), 96)

        let spent = status(.locked, organizeUsed: 500)
        XCTAssertEqual(TrialRemaining.value(status: spent, meter: .organize, isAppStoreChannel: true), 0)
    }
}
