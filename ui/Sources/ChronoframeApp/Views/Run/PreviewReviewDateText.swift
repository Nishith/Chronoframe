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
        includesTime: Bool = false,
        locale: Locale = .current
    ) -> String {
        let time: Date.FormatStyle.TimeStyle = includesTime ? .shortened : .omitted
        let timeZone = ReviewDateDay.bucketTimeZone(for: source, bucketTimeZoneOffsetSeconds: bucketTimeZoneOffsetSeconds)
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: time, locale: locale, timeZone: timeZone))
    }

    /// The secondary line under a row that has a date alternative, with its
    /// accessibility label. With a chosen date it names both dates; with none it
    /// shows only the alternative. `nil` when the row has no alternative.
    /// Templates are looked up first and filled in afterwards, never the sentence.
    static func alternativeSummary(
        for item: PreviewReviewItem,
        locale: Locale = .current
    ) -> (text: String, accessibility: String)? {
        guard let alternative = item.alternativeDate else { return nil }
        let alternativeTitle = AppLocalization.string(alternative.source.title)
        let alternativeText = string(for: alternative.date, source: alternative.source, locale: locale)

        guard let selected = item.resolvedDate else {
            return (
                text: String(format: AppLocalization.string("%@: %@"), alternativeTitle, alternativeText),
                accessibility: String(
                    format: AppLocalization.string("No date found. Alternative date %@, %@."),
                    alternativeTitle,
                    alternativeText
                )
            )
        }

        let selectedTitle = AppLocalization.string(item.dateSource.title)
        let selectedText = string(
            for: selected,
            source: item.dateSource,
            bucketTimeZoneOffsetSeconds: item.bucketTimeZoneOffsetSeconds,
            locale: locale
        )
        return (
            text: String(
                format: AppLocalization.string("%@: %@ · %@: %@"),
                selectedTitle,
                selectedText,
                alternativeTitle,
                alternativeText
            ),
            accessibility: String(
                format: AppLocalization.string("Chosen date %@, %@. Alternative date %@, %@"),
                selectedTitle,
                selectedText,
                alternativeTitle,
                alternativeText
            )
        )
    }
}
