import AppKit
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

/// The narrowest each column of the Fix Camera Clock table may get, measured
/// from the widest text it has to show. SwiftUI otherwise gives the five columns
/// equal widths, which cuts off two-digit hours and the German "moves" badge.
struct BatchClockColumnWidths: Equatable {
    var file: CGFloat
    /// Both Date Now and New Date.
    var date: CGFloat
    var folderNow: CGFloat
    /// What Folder Now asks for: its own title too, which in German is wider than a
    /// folder. Only this gives way when the narrowest sheet has no room for it.
    var folderNowIdeal: CGFloat
    /// The folder, the gap and the "moves" badge side by side.
    var newFolder: CGFloat

    static let badgeSpacing: CGFloat = 6
    /// A usual camera file name. Longer names are shortened in the middle.
    private static let sampleFileName = "DSC_00000.JPG"
    /// Covers the difference between this measurement and SwiftUI's own.
    private static let slack: CGFloat = 2
    /// `MeridianStatusBadge` around its title: padding, dot and gap.
    private static let badgeChrome: CGFloat = 9 * 2 + 5 + 6

    /// On the main actor for the header cell it measures.
    @MainActor
    static func fitting(
        locale: Locale,
        movesTitle: String,
        folderNowTitle: String
    ) -> BatchClockColumnWidths {
        let body = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let badgeFont = NSFont.systemFont(ofSize: DesignTokens.Typography.TypeStyle.label.baseSize, weight: .medium)
        let digit = widestDigit(in: body)
        func measure(_ text: String, _ font: NSFont) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: font]).width)
        }
        // Every digit becomes the widest one, so no real date is wider.
        func widened(_ text: String) -> String {
            String(text.map { $0.isASCII && $0.isNumber ? digit : $0 })
        }

        // Every month name, with a two-digit day and hour, morning and evening.
        let calendar = utcCalendar
        var date: CGFloat = 0
        for month in 1...12 {
            for hour in [10, 22] {
                guard let sample = calendar.date(
                    from: DateComponents(year: 2028, month: month, day: 28, hour: hour, minute: 48)
                ) else { continue }
                let text = PreviewReviewDateText.string(
                    for: sample, source: .photoMetadata, bucketTimeZoneOffsetSeconds: 0,
                    includesTime: true, locale: locale
                )
                date = max(date, measure(widened(text), body))
            }
        }

        let folder = measure(widened("0000/00/00"), body)
        let folderNowHeader = ceil(NSTableHeaderCell(textCell: folderNowTitle).cellSize.width)
        let badge = measure(movesTitle, badgeFont) + badgeChrome
        return BatchClockColumnWidths(
            file: measure(widened(sampleFileName), body) + slack,
            date: date + slack,
            folderNow: folder + slack,
            folderNowIdeal: max(folder, folderNowHeader) + slack,
            newFolder: folder + badgeSpacing + badge + slack
        )
    }

    private static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    private static func widestDigit(in font: NSFont) -> Character {
        let digits: [Character] = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"]
        return digits.max { left, right in
            (String(left) as NSString).size(withAttributes: [.font: font]).width
                < (String(right) as NSString).size(withAttributes: [.font: font]).width
        } ?? "0"
    }
}
