#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

/// Formats review-row dates on the calendar day Chronoframe will actually use.
///
/// `DateClassification.bucket` files by the UTC day unless an EXIF offset is known,
/// and filename dates are midnight UTC (`FilenameDateParser`), so formatting them in
/// the Mac's local zone shows the previous day for anyone west of UTC. Only a date the
/// user picked in the date picker is shown in their local zone, as it was entered.
enum PreviewReviewDateText {
    static func string(
        for date: Date,
        source: DateResolutionSource,
        bucketTimeZoneOffsetSeconds: Int? = nil,
        locale: Locale = .current
    ) -> String {
        guard let timeZone = timeZone(for: source, bucketTimeZoneOffsetSeconds: bucketTimeZoneOffsetSeconds) else {
            return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale))
        }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone))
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

    /// `nil` means "the viewer's local zone".
    private static func timeZone(for source: DateResolutionSource, bucketTimeZoneOffsetSeconds: Int?) -> TimeZone? {
        if source == .userOverride {
            return nil
        }
        if source != .filename,
           let offset = bucketTimeZoneOffsetSeconds,
           let timeZone = TimeZone(secondsFromGMT: offset) {
            return timeZone
        }
        return TimeZone(secondsFromGMT: 0)
    }
}
