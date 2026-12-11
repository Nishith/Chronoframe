import ChronoframeCore
import XCTest
@testable import ChronoframeApp

final class PreviewReviewDateTextTests: XCTestCase {
    private let enUS = Locale(identifier: "en_US")
    private var originalDefaultTimeZone: TimeZone!

    override func setUp() {
        super.setUp()
        originalDefaultTimeZone = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "America/Los_Angeles")!
    }

    override func tearDown() {
        NSTimeZone.default = originalDefaultTimeZone
        super.tearDown()
    }

    private func utcMidnight(_ iso: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: iso))
    }

    func testFilenameDateShowsItsUTCDayEvenWhenTheMacIsWestOfUTC() throws {
        let filenameDate = try utcMidnight("2019-07-14T00:00:00Z")

        XCTAssertEqual(
            PreviewReviewDateText.string(for: filenameDate, source: .filename, locale: enUS),
            "Jul 14, 2019"
        )
        // The naive local-zone format is the regression this guards against.
        var localCalendar = Calendar(identifier: .gregorian)
        localCalendar.timeZone = NSTimeZone.default
        XCTAssertEqual(localCalendar.component(.day, from: filenameDate), 13)
    }

    func testMetadataDateShowsTheDayInItsKnownOffset() throws {
        // 2026-01-01 02:00 +05:00 is 2025-12-31 21:00 UTC and 13:00 in Los Angeles.
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2025-12-31T21:00:00Z"))

        XCTAssertEqual(
            PreviewReviewDateText.string(
                for: instant,
                source: .photoMetadata,
                bucketTimeZoneOffsetSeconds: 5 * 3600,
                locale: enUS
            ),
            "Jan 1, 2026"
        )
    }

    func testOffsetLessMetadataDateShowsTheUTCDayItBucketsInto() throws {
        let instant = try utcMidnight("2000-01-01T00:00:00Z")

        XCTAssertEqual(
            PreviewReviewDateText.string(for: instant, source: .photoMetadata, locale: enUS),
            "Jan 1, 2000"
        )
    }

    func testFilenameDateIgnoresAnyOffset() throws {
        let filenameDate = try utcMidnight("2019-07-14T00:00:00Z")

        XCTAssertEqual(
            PreviewReviewDateText.string(
                for: filenameDate,
                source: .filename,
                bucketTimeZoneOffsetSeconds: -8 * 3600,
                locale: enUS
            ),
            "Jul 14, 2019"
        )
    }

    func testUserOverrideShowsTheUTCDayItBucketsInto() throws {
        // A date saved as midnight UTC of the chosen day (what the picker and the
        // alternative button store); local Los Angeles would call it Jul 13.
        let stored = try utcMidnight("2019-07-14T00:00:00Z")

        XCTAssertEqual(
            PreviewReviewDateText.string(for: stored, source: .userOverride, locale: enUS),
            "Jul 14, 2019"
        )
    }

    // MARK: - Alternative summary (Google Takeout)

    private func makeRow(
        resolvedDate: Date?,
        source: DateResolutionSource,
        alternative: DateReviewAlternative?,
        offset: Int? = nil
    ) -> PreviewReviewItem {
        PreviewReviewItem(
            sourcePath: "/src/IMG_0001.HEIC",
            identityRawValue: "1024_deadbeefcafe",
            resolvedDate: resolvedDate,
            dateSource: source,
            dateConfidence: resolvedDate == nil ? .unknown : .high,
            plannedDestinationPath: nil,
            status: .ready,
            issues: resolvedDate == nil ? [.unknownDate] : [.conflictingDates],
            alternativeDate: alternative,
            bucketTimeZoneOffsetSeconds: offset
        )
    }

    func testAlternativeSummaryWithAChosenDateIsUnchanged() throws {
        let item = makeRow(
            resolvedDate: try utcMidnight("2019-07-14T00:00:00Z"),
            source: .photoMetadata,
            alternative: DateReviewAlternative(date: try utcMidnight("2015-03-02T00:00:00Z"), source: .filename)
        )

        let summary = try XCTUnwrap(PreviewReviewDateText.alternativeSummary(for: item, locale: enUS))

        XCTAssertEqual(summary.text, "Photo Metadata: Jul 14, 2019 · Filename: Mar 2, 2015")
        XCTAssertEqual(
            summary.accessibility,
            "Chosen date Photo Metadata, Jul 14, 2019. Alternative date Filename, Mar 2, 2015"
        )
    }

    func testAlternativeSummaryWithNoDateShowsOnlyTheAlternative() throws {
        let item = makeRow(
            resolvedDate: nil,
            source: .unknown,
            alternative: DateReviewAlternative(date: try utcMidnight("2012-12-25T00:00:00Z"), source: .takeoutMetadata)
        )

        let summary = try XCTUnwrap(PreviewReviewDateText.alternativeSummary(for: item, locale: enUS))

        XCTAssertEqual(summary.text, "Google Takeout: Dec 25, 2012")
        XCTAssertFalse(summary.text.contains("Unknown"))
        XCTAssertFalse(summary.text.contains("·"))
    }

    func testAccessibilityTextForANoDateRow() throws {
        let item = makeRow(
            resolvedDate: nil,
            source: .unknown,
            alternative: DateReviewAlternative(date: try utcMidnight("2012-12-25T00:00:00Z"), source: .takeoutMetadata)
        )

        let summary = try XCTUnwrap(PreviewReviewDateText.alternativeSummary(for: item, locale: enUS))

        XCTAssertEqual(summary.accessibility, "No date found. Alternative date Google Takeout, Dec 25, 2012.")
    }

    func testNoAlternativeGivesNoSummary() throws {
        XCTAssertNil(PreviewReviewDateText.alternativeSummary(
            for: makeRow(resolvedDate: nil, source: .unknown, alternative: nil),
            locale: enUS
        ))
        XCTAssertNil(PreviewReviewDateText.alternativeSummary(
            for: makeRow(resolvedDate: try utcMidnight("2019-07-14T00:00:00Z"), source: .photoMetadata, alternative: nil),
            locale: enUS
        ))
    }

    func testTakeoutAlternativeIsShownAsItsUTCDay() throws {
        // 2019-07-15 03:00 UTC is still July 14 in Los Angeles (the test's zone).
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2019-07-15T03:00:00Z"))
        var localCalendar = Calendar(identifier: .gregorian)
        localCalendar.timeZone = NSTimeZone.default
        XCTAssertEqual(localCalendar.component(.day, from: instant), 14)

        let noDate = makeRow(
            resolvedDate: nil,
            source: .unknown,
            alternative: DateReviewAlternative(date: instant, source: .takeoutMetadata)
        )
        XCTAssertEqual(
            PreviewReviewDateText.alternativeSummary(for: noDate, locale: enUS)?.text,
            "Google Takeout: Jul 15, 2019"
        )

        // An EXIF offset on the chosen date never moves the Takeout date's day.
        let withDate = makeRow(
            resolvedDate: try utcMidnight("2019-01-01T00:00:00Z"),
            source: .photoMetadata,
            alternative: DateReviewAlternative(date: instant, source: .takeoutMetadata),
            offset: -8 * 3600
        )
        XCTAssertEqual(
            PreviewReviewDateText.alternativeSummary(for: withDate, locale: enUS)?.text,
            "Photo Metadata: Dec 31, 2018 · Google Takeout: Jul 15, 2019"
        )
        XCTAssertEqual(
            PreviewReviewDateText.string(for: instant, source: .takeoutMetadata, locale: enUS),
            "Jul 15, 2019"
        )
    }

    // MARK: - Batch camera-clock corrections carry an offset (BCL C-05)

    func testUserOverrideWithAnOffsetFormatsInThatOffset() throws {
        // 2025-12-31 21:00 UTC is 2026-01-01 02:00 at +05:00, and 13:00 in Los Angeles.
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2025-12-31T21:00:00Z"))

        XCTAssertEqual(
            PreviewReviewDateText.string(
                for: instant,
                source: .userOverride,
                bucketTimeZoneOffsetSeconds: 5 * 3600,
                locale: enUS
            ),
            "Jan 1, 2026"
        )
    }

    func testUserOverrideWithoutAnOffsetStillFormatsInTheViewersZone() throws {
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2025-12-31T21:00:00Z"))

        XCTAssertEqual(
            PreviewReviewDateText.string(for: instant, source: .userOverride, locale: enUS),
            "Dec 31, 2025"
        )
        XCTAssertEqual(
            PreviewReviewDateText.string(
                for: instant,
                source: .userOverride,
                bucketTimeZoneOffsetSeconds: nil,
                locale: enUS
            ),
            "Dec 31, 2025"
        )
    }

    func testTheDateCanShowItsTimeInTheSameZone() throws {
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2025-12-31T21:00:00Z"))

        let text = PreviewReviewDateText.string(
            for: instant,
            source: .photoMetadata,
            bucketTimeZoneOffsetSeconds: 5 * 3600,
            includesTime: true,
            locale: enUS
        )
        XCTAssertTrue(text.hasPrefix("Jan 1, 2026"), text)
        XCTAssertTrue(text.contains("2:00"), text)
    }
}
