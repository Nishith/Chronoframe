#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

/// How much of the free allowance is left on a meter, for the screens that
/// quote it (FRX C-06).
///
/// One definition, shared with the indicator's rules: a number is only returned
/// when it is a real, readable balance for someone the allowance applies to.
public enum TrialRemaining {
    /// Nil when not the App Store channel, unlocked, loading, unconfirmed,
    /// unknown or unavailable.
    ///
    /// - Not the App Store channel: that build is unrestricted and meters
    ///   nothing, so a count would describe a limit that does not exist.
    /// - Unlocked: there is no limit.
    /// - Unconfirmed (`verificationUnavailable`, `unverified`): this customer
    ///   may already have paid. The screens that quote this number describe a
    ///   spent trial and offer a purchase, which the gate deliberately does not
    ///   do for them (`purchaseUnconfirmed`).
    /// - Loading, unknown or unavailable: nothing is known. An unreadable
    ///   ledger reports zero to the gate so it fails closed, and that zero must
    ///   never be quoted as the customer's own balance.
    public static func value(
        status: TrialStatus,
        meter: TrialMeter,
        isAppStoreChannel: Bool
    ) -> Int? {
        guard isAppStoreChannel else { return nil }
        guard !status.isUnlocked, !status.entitlement.isResolving else { return nil }
        guard !status.entitlement.isUnconfirmed else { return nil }
        return status.remaining(for: meter)
    }
}
