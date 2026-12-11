#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

/// Formats review-row dates on the calendar day Chronoframe will actually use.
///
/// `DateClassification.bucket` files by the UTC day unless an EXIF offset is known,
/// filename dates are midnight UTC (`FilenameDateParser`), and a date the user entered
/// is stored as midnight UTC of the chosen day (`ReviewDateDay`), so formatting any of
/// them in the Mac's local zone would show the previous day for anyone west of UTC.
/// The rule lives in `ReviewDateDay.bucketTimeZone`.
enum PreviewReviewDateText {
    static func string(
        for date: Date,
        source: DateResolutionSource,
        bucketTimeZoneOffsetSeconds: Int? = nil,
        locale: Locale = .current
    ) -> String {
        let timeZone = ReviewDateDay.bucketTimeZone(for: source, bucketTimeZoneOffsetSeconds: bucketTimeZoneOffsetSeconds)
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone))
    }
}
