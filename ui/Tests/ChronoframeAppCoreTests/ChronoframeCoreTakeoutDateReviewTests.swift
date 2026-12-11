import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreTakeoutDateReviewTests: XCTestCase {
    private let scanDate = TakeoutFixtureBuilder.scanDate

    private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        TakeoutFixtureBuilder.utc(year, month, day, hour, minute)
    }

    private func photoMetadata(
        _ date: Date,
        offset: Int? = nil,
        issue: PreviewReviewIssueKind? = nil,
        alternative: DateReviewAlternative? = nil
    ) -> ResolvedMediaDate {
        ResolvedMediaDate(
            date: date,
            source: .photoMetadata,
            confidence: .high,
            bucketTimeZoneOffsetSeconds: offset,
            dateReviewIssue: issue,
            alternativeDate: alternative
        )
    }

    private func apply(_ takeout: Date?, to resolved: ResolvedMediaDate) -> ResolvedMediaDate {
        TakeoutDateReview.applying(takeoutDate: takeout, to: resolved, scanDate: scanDate)
    }

    func testNilTakeoutDateReturnsInputUnchanged() {
        let inputs = [
            ResolvedMediaDate.unknown,
            photoMetadata(utc(2019, 6, 3, 12)),
            photoMetadata(
                utc(2001, 7, 14),
                offset: 19_800,
                issue: .conflictingDates,
                alternative: DateReviewAlternative(date: utc(2019, 7, 14), source: .filename)
            ),
        ]
        for input in inputs {
            XCTAssertEqual(apply(nil, to: input), input)
        }
    }

    // TF-15
    func testNoDateRowGetsTheAlternativeAndKeepsItsUnknownDateFlag() {
        let takeout = utc(2017, 3, 15, 12)

        let result = apply(takeout, to: .unknown)

        XCTAssertNil(result.date)
        XCTAssertEqual(result.source, .unknown)
        XCTAssertEqual(result.confidence, .unknown)
        XCTAssertNil(result.dateReviewIssue)
        XCTAssertEqual(result.alternativeDate, DateReviewAlternative(date: takeout, source: .takeoutMetadata))
    }

    // TF-02
    func testDifferenceOverOneDayFlagsConflictAndOffersTakeout() {
        let resolved = photoMetadata(utc(2024, 11, 2, 12))
        let takeout = utc(2018, 7, 21, 10)

        let result = apply(takeout, to: resolved)

        XCTAssertEqual(result.dateReviewIssue, .conflictingDates)
        XCTAssertEqual(result.alternativeDate, DateReviewAlternative(date: takeout, source: .takeoutMetadata))
        XCTAssertEqual(result.date, resolved.date)

        // Exactly two calendar days apart is already a conflict.
        let twoDays = apply(utc(2019, 6, 5, 12), to: photoMetadata(utc(2019, 6, 3, 12)))
        XCTAssertEqual(twoDays.dateReviewIssue, .conflictingDates)
    }

    // TF-16
    func testDifferenceOfOneDayDoesNotFlag() {
        // 23:30 and 00:10 are 40 minutes apart but on different days.
        let resolved = photoMetadata(utc(2019, 6, 3, 23, 30))
        XCTAssertEqual(apply(utc(2019, 6, 4, 0, 10), to: resolved), resolved)
        XCTAssertEqual(apply(utc(2019, 6, 2, 0, 5), to: resolved), resolved)
        XCTAssertEqual(apply(utc(2019, 6, 3, 1, 0), to: resolved), resolved)
    }

    // TF-14
    func testTakeoutReplacesTheFilenameAlternative() {
        let filenameAlternative = DateReviewAlternative(date: utc(2019, 6, 3), source: .filename)
        let resolved = photoMetadata(utc(2000, 1, 1), issue: .conflictingDates, alternative: filenameAlternative)
        let takeout = utc(2019, 6, 3, 16)

        let result = apply(takeout, to: resolved)

        XCTAssertEqual(result.dateReviewIssue, .conflictingDates)
        XCTAssertEqual(result.alternativeDate, DateReviewAlternative(date: takeout, source: .takeoutMetadata))
    }

    func testAgreeingTakeoutLeavesAFilenameConflictUntouched() {
        let filenameAlternative = DateReviewAlternative(date: utc(2019, 7, 14), source: .filename)
        let resolved = photoMetadata(utc(2001, 7, 14), issue: .conflictingDates, alternative: filenameAlternative)

        XCTAssertEqual(apply(utc(2001, 7, 14, 9), to: resolved), resolved)
        XCTAssertEqual(apply(utc(2001, 7, 15, 9), to: resolved), resolved)
    }

    func testDayComparisonUsesTheBucketOffset() {
        // 22:00 UTC at +05:00 files under the next day, June 4.
        let ahead = photoMetadata(utc(2019, 6, 3, 22), offset: 18_000)
        let aheadTakeout = utc(2019, 6, 5, 10)
        XCTAssertEqual(apply(aheadTakeout, to: ahead), ahead, "June 4 and June 5 are one day apart")
        XCTAssertEqual(
            apply(aheadTakeout, to: photoMetadata(utc(2019, 6, 3, 22))).dateReviewIssue,
            .conflictingDates,
            "without the offset the same instant is June 3, two days away"
        )

        // 02:00 UTC at -06:00 files under the previous day, June 3.
        let behind = photoMetadata(utc(2019, 6, 4, 2), offset: -21_600)
        let behindResult = apply(aheadTakeout, to: behind)
        XCTAssertEqual(behindResult.dateReviewIssue, .conflictingDates)
        XCTAssertEqual(apply(aheadTakeout, to: photoMetadata(utc(2019, 6, 4, 2))), photoMetadata(utc(2019, 6, 4, 2)))
    }

    // AGENTS-INVARIANT: TKO-A
    func testTakeoutNeverChangesDateSourceConfidenceOrBucket() {
        let takeouts = [utc(2017, 3, 15, 12), utc(2019, 6, 3, 12), utc(2030, 1, 1)]
        let inputs = [
            ResolvedMediaDate.unknown,
            photoMetadata(utc(2019, 6, 3, 12)),
            photoMetadata(utc(2024, 11, 2, 12), offset: 19_800),
            ResolvedMediaDate(date: utc(2024, 11, 2, 12), source: .fileSystemCreation, confidence: .low),
            ResolvedMediaDate(date: utc(2019, 6, 3), source: .filename, confidence: .medium),
            photoMetadata(
                utc(2000, 1, 1),
                issue: .conflictingDates,
                alternative: DateReviewAlternative(date: utc(2019, 6, 3), source: .filename)
            ),
        ]
        let rules = PlannerNamingRules.chronoframeDefault

        for input in inputs {
            for takeout in takeouts {
                let result = apply(takeout, to: input)
                XCTAssertEqual(result.date, input.date)
                XCTAssertEqual(result.source, input.source)
                XCTAssertEqual(result.confidence, input.confidence)
                XCTAssertEqual(result.bucketTimeZoneOffsetSeconds, input.bucketTimeZoneOffsetSeconds)
                XCTAssertNotEqual(result.source, .takeoutMetadata)
                XCTAssertEqual(
                    DateClassification.bucket(
                        for: result.date,
                        timeZoneOffsetSeconds: result.bucketTimeZoneOffsetSeconds,
                        namingRules: rules
                    ),
                    DateClassification.bucket(
                        for: input.date,
                        timeZoneOffsetSeconds: input.bucketTimeZoneOffsetSeconds,
                        namingRules: rules
                    )
                )
            }
        }
    }

    func testSourceTitleIsGoogleTakeoutAndRoundTripsThroughCodable() throws {
        XCTAssertEqual(DateResolutionSource.takeoutMetadata.rawValue, "takeoutMetadata")
        XCTAssertEqual(DateResolutionSource.takeoutMetadata.title, "Google Takeout")

        let alternative = DateReviewAlternative(date: utc(2018, 7, 21, 10), source: .takeoutMetadata)
        let decoded = try JSONDecoder().decode(
            DateReviewAlternative.self,
            from: JSONEncoder().encode(alternative)
        )
        XCTAssertEqual(decoded, alternative)

        let resolved = apply(utc(2018, 7, 21, 10), to: photoMetadata(utc(2024, 11, 2, 12)))
        let decodedResolved = try JSONDecoder().decode(
            ResolvedMediaDate.self,
            from: JSONEncoder().encode(resolved)
        )
        XCTAssertEqual(decodedResolved, resolved)
    }

    // MARK: - A kept date applies to the alternative it was kept against

    private let identity = FileIdentity(size: 9, digest: "keep")

    private func override(accepted source: DateResolutionSource?) -> ReviewOverride {
        ReviewOverride(
            identity: identity,
            sourcePath: "/src/a.jpg",
            dateConflictAccepted: true,
            dateConflictAcceptedSource: source
        )
    }

    private func conflict(offering source: DateResolutionSource) -> ResolvedMediaDate {
        photoMetadata(
            utc(2000, 1, 1),
            issue: .conflictingDates,
            alternative: DateReviewAlternative(date: utc(2019, 6, 3), source: source)
        )
    }

    func testAnOldKeepDoesNotHideATakeoutOffer() {
        // A Keep saved before Takeout dates recorded no source: it was made
        // against a filename date and must not answer a later Takeout offer.
        let offered = conflict(offering: .takeoutMetadata)

        XCTAssertEqual(offered.applying(override(accepted: nil)), offered)
        // It still answers the filename conflict it was made for.
        let kept = conflict(offering: .filename).applying(override(accepted: nil))
        XCTAssertNil(kept.alternativeDate)
        XCTAssertNil(kept.dateReviewIssue)
    }

    func testAKeepAppliesOnlyToTheSourceItWasMadeAgainst() {
        let takeoutKeep = override(accepted: .takeoutMetadata)
        let filenameKeep = override(accepted: .filename)

        let keptTakeout = conflict(offering: .takeoutMetadata).applying(takeoutKeep)
        XCTAssertNil(keptTakeout.alternativeDate)
        XCTAssertNil(keptTakeout.dateReviewIssue)
        XCTAssertEqual(keptTakeout.date, utc(2000, 1, 1), "the chosen date is never changed")

        XCTAssertEqual(conflict(offering: .filename).applying(takeoutKeep), conflict(offering: .filename))
        XCTAssertEqual(conflict(offering: .takeoutMetadata).applying(filenameKeep), conflict(offering: .takeoutMetadata))
        XCTAssertNil(conflict(offering: .filename).applying(filenameKeep).alternativeDate)
    }

    func testReviewOverrideKeepSourceRoundTripsAndOldJSONHasNone() throws {
        let kept = override(accepted: .takeoutMetadata)
        let decoded = try JSONDecoder().decode(ReviewOverride.self, from: JSONEncoder().encode(kept))
        XCTAssertEqual(decoded.dateConflictAcceptedSource, .takeoutMetadata)

        // A record written before the source existed has no such key.
        let old = try JSONEncoder().encode(override(accepted: nil))
        XCTAssertFalse(try XCTUnwrap(String(data: old, encoding: .utf8)).contains("dateConflictAcceptedSource"))
        XCTAssertNil(try JSONDecoder().decode(ReviewOverride.self, from: old).dateConflictAcceptedSource)

        // A source on a decision that is not a kept date is dropped.
        XCTAssertNil(
            ReviewOverride(identity: identity, sourcePath: "/src/a.jpg", dateConflictAcceptedSource: .filename)
                .dateConflictAcceptedSource
        )
    }
}
