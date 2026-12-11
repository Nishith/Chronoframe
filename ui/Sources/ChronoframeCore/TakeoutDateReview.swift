import Foundation

/// What the planner learned from Google Takeout sidecars in one planning pass.
/// In memory only: the planning result carries it for tests. Neither the app
/// nor the CLI reads it, and nothing persists or shows it.
public struct TakeoutPlanSummary: Equatable, Sendable {
    /// Sidecars paired with exactly one photo or video.
    public var matchedSidecars: Int
    /// Photos whose review row received a Takeout date as its alternative.
    public var datesOffered: Int
    /// Sidecars whose recorded date was unusable.
    public var rejectedDates: Int
    /// Photos whose sidecars do not give one agreed date (D-TKO-103).
    public var disagreeing: Int
    /// Sidecars that name more than one photo.
    public var ambiguous: Int
    /// `.json` files that belong to no photo.
    public var unmatched: Int
    /// Exact-name sidecars of a photo that could not be read.
    public var unreadable: Int

    public init(
        matchedSidecars: Int = 0,
        datesOffered: Int = 0,
        rejectedDates: Int = 0,
        disagreeing: Int = 0,
        ambiguous: Int = 0,
        unmatched: Int = 0,
        unreadable: Int = 0
    ) {
        self.matchedSidecars = matchedSidecars
        self.datesOffered = datesOffered
        self.rejectedDates = rejectedDates
        self.disagreeing = disagreeing
        self.ambiguous = ambiguous
        self.unmatched = unmatched
        self.unreadable = unreadable
    }
}

/// Offers a Google Takeout capture date in the existing date review. The offer
/// fills only `alternativeDate` and `dateReviewIssue`. The chosen date, its
/// source, its confidence and its bucket offset are never touched, so a
/// destination path never depends on a Takeout date until the user picks it.
public enum TakeoutDateReview {
    /// `scanDate` is part of the contract signature. The sidecar reader has
    /// already refused a date later than the scan date, so no rule reads it here.
    public static func applying(
        takeoutDate: Date?,
        to resolved: ResolvedMediaDate,
        scanDate: Date
    ) -> ResolvedMediaDate {
        guard let takeoutDate else { return resolved }
        let alternative = DateReviewAlternative(date: takeoutDate, source: .takeoutMetadata)

        // No usable date: the row keeps its unknown-date flag and gains the offer.
        guard let resolvedDate = resolved.date else {
            var offered = resolved
            offered.alternativeDate = alternative
            return offered
        }

        // Same day comparison as the filename conflict: the resolved date on
        // the calendar day it files under, the Takeout date as a UTC wall clock.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let resolvedWallClock = resolvedDate.addingTimeInterval(TimeInterval(resolved.bucketTimeZoneOffsetSeconds ?? 0))
        let resolvedDay = calendar.startOfDay(for: resolvedWallClock)
        let takeoutDay = calendar.startOfDay(for: takeoutDate)
        let dayDifference = abs(calendar.dateComponents([.day], from: resolvedDay, to: takeoutDay).day ?? 0)
        guard dayDifference > 1 else { return resolved }

        var conflicted = resolved
        conflicted.dateReviewIssue = .conflictingDates
        conflicted.alternativeDate = alternative
        return conflicted
    }
}
