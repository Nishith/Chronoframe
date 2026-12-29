import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCorePreviewReviewModelsTests: XCTestCase {
    // AGENTS-INVARIANT: 36
    func testReviewDayUsesACorrectedDatesOffsetAndUTCOtherwise() throws {
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        XCTAssertEqual(
            ReviewDateDay.bucketTimeZone(for: .userOverride, bucketTimeZoneOffsetSeconds: 19_800),
            TimeZone(secondsFromGMT: 19_800),
            "A camera-clock correction is filed under its offset's day"
        )
        XCTAssertEqual(ReviewDateDay.bucketTimeZone(for: .userOverride, bucketTimeZoneOffsetSeconds: nil), utc)
        XCTAssertEqual(ReviewDateDay.bucketTimeZone(for: .filename, bucketTimeZoneOffsetSeconds: 19_800), utc)
        XCTAssertEqual(
            ReviewDateDay.bucketTimeZone(for: .photoMetadata, bucketTimeZoneOffsetSeconds: -28_800),
            TimeZone(secondsFromGMT: -28_800)
        )
    }

    func testUserVisibleTitlesCoverAllReviewStates() {
        XCTAssertEqual(
            DateResolutionSource.allCases.map(\.title),
            ["Photo Metadata", "Video Metadata", "Photos Capture Date", "Filename", "Created Date", "Modified Date", "Edited", "Unknown", "Google Takeout"]
        )
        XCTAssertEqual(
            DateResolutionConfidence.allCases.map(\.title),
            ["High", "Medium", "Low", "Unknown"]
        )
        XCTAssertEqual(
            PreviewReviewStatus.allCases.map(\.title),
            ["Ready", "Already There", "Exact Copy", "Needs Attention"]
        )
        XCTAssertEqual(
            PreviewReviewIssueKind.allCases.map(\.title),
            ["Unknown date", "Low confidence date", "Conflicting dates", "Exact Copy", "Already There", "Could not read file"]
        )
    }

    func testTakeoutMetadataSourceRoundTripsThroughAReviewRow() throws {
        XCTAssertEqual(DateResolutionSource.takeoutMetadata.rawValue, "takeoutMetadata")
        let row = PreviewReviewItem(
            sourcePath: "/source/IMG_1.jpg",
            identityRawValue: nil,
            resolvedDate: nil,
            dateSource: .unknown,
            dateConfidence: .unknown,
            plannedDestinationPath: nil,
            status: .ready,
            issues: [.unknownDate],
            alternativeDate: DateReviewAlternative(date: Date(timeIntervalSince1970: 1_500_000_000), source: .takeoutMetadata)
        )

        let encoded = try JSONEncoder().encode(row)
        XCTAssertTrue(String(decoding: encoded, as: UTF8.self).contains(#""takeoutMetadata""#))
        let decoded = try JSONDecoder().decode(PreviewReviewItem.self, from: encoded)

        XCTAssertEqual(decoded, row)
        XCTAssertEqual(decoded.alternativeDate?.source, .takeoutMetadata)
    }

    func testLegacyPreviewReviewRowDecodesWithoutAlternativeDate() throws {
        let legacyRow = #"{"sourcePath":"/source/IMG_20190714_120000.jpg","dateSource":"photoMetadata","dateConfidence":"high","status":"ready","issues":["conflictingDates"]}"#
        let decoded = try JSONDecoder().decode(PreviewReviewItem.self, from: Data(legacyRow.utf8))

        XCTAssertEqual(decoded.sourcePath, "/source/IMG_20190714_120000.jpg")
        XCTAssertEqual(decoded.issues, [.conflictingDates])
        XCTAssertNil(decoded.alternativeDate)
    }

    func testReviewOverrideNormalizesEventNamesAndAppliesDateOnlyWhenPresent() {
        let identity = FileIdentity(size: 12, digest: "abc")
        let original = ResolvedMediaDate(date: Date(timeIntervalSince1970: 10), source: .filename, confidence: .medium)
        let overrideDate = Date(timeIntervalSince1970: 20)

        XCTAssertEqual(ReviewOverride.normalizedEventName("  Birthday  "), "Birthday")
        XCTAssertNil(ReviewOverride.normalizedEventName("   "))
        XCTAssertEqual(original.applying(nil), original)
        XCTAssertEqual(
            original.applying(ReviewOverride(identity: identity, sourcePath: "/source/a.jpg", eventName: "  Beach  ")),
            original
        )

        let overridden = original.applying(
            ReviewOverride(identity: identity, sourcePath: "/source/a.jpg", captureDate: overrideDate)
        )
        XCTAssertEqual(overridden.date, overrideDate)
        XCTAssertEqual(overridden.source, .userOverride)
        XCTAssertEqual(overridden.confidence, .high)
    }

    func testAcceptedDateConflictClearsOnlyTheReviewWarning() throws {
        let identity = FileIdentity(size: 12, digest: "abc")
        let conflicted = ResolvedMediaDate(
            date: Date(timeIntervalSince1970: 10),
            source: .photoMetadata,
            confidence: .high,
            bucketTimeZoneOffsetSeconds: 19_800,
            dateReviewIssue: .conflictingDates,
            alternativeDate: DateReviewAlternative(date: Date(timeIntervalSince1970: 20), source: .filename)
        )

        let kept = conflicted.applying(
            ReviewOverride(identity: identity, sourcePath: "/source/a.jpg", dateConflictAccepted: true)
        )

        XCTAssertEqual(
            kept,
            ResolvedMediaDate(
                date: conflicted.date,
                source: .photoMetadata,
                confidence: .high,
                bucketTimeZoneOffsetSeconds: 19_800
            )
        )

        // Overrides and rows written before the field existed still decode.
        let current = ReviewOverride(identity: identity, sourcePath: "/source/a.jpg", eventName: "Beach")
        var legacyFields = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(current)) as? [String: Any]
        )
        legacyFields.removeValue(forKey: "dateConflictAccepted")
        let legacyOverride = try JSONDecoder().decode(
            ReviewOverride.self,
            from: JSONSerialization.data(withJSONObject: legacyFields)
        )
        XCTAssertEqual(legacyOverride, current)
        let legacyRow = #"{"sourcePath":"/source/a.jpg","dateSource":"photoMetadata","dateConfidence":"high","status":"ready","issues":[]}"#
        XCTAssertNil(try JSONDecoder().decode(PreviewReviewItem.self, from: Data(legacyRow.utf8)).dateConflictAccepted)
    }

    func testReviewOverrideDecodesWithoutOffsetOrBatchID() throws {
        let identity = FileIdentity(size: 5, digest: "abc")
        let batchID = UUID()
        let current = ReviewOverride(
            identity: identity,
            sourcePath: "/source/a.jpg",
            captureDate: Date(timeIntervalSince1970: 1_700_000_000),
            eventName: "Beach",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            bucketTimeZoneOffsetSeconds: 18_000,
            batchID: batchID
        )

        // New fields round-trip.
        let roundTripped = try JSONDecoder().decode(ReviewOverride.self, from: JSONEncoder().encode(current))
        XCTAssertEqual(roundTripped, current)
        XCTAssertEqual(roundTripped.bucketTimeZoneOffsetSeconds, 18_000)
        XCTAssertEqual(roundTripped.batchID, batchID)

        // JSON written before the fields existed decodes with both nil.
        var legacyFields = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(current)) as? [String: Any]
        )
        legacyFields.removeValue(forKey: "bucketTimeZoneOffsetSeconds")
        legacyFields.removeValue(forKey: "batchID")
        let legacy = try JSONDecoder().decode(ReviewOverride.self, from: JSONSerialization.data(withJSONObject: legacyFields))
        XCTAssertNil(legacy.bucketTimeZoneOffsetSeconds)
        XCTAssertNil(legacy.batchID)
        XCTAssertEqual(legacy.captureDate, current.captureDate)
        XCTAssertEqual(legacy.eventName, "Beach")

        // The memberwise initializer defaults both to nil, so existing call sites are unchanged.
        let plain = ReviewOverride(identity: identity, sourcePath: "/source/a.jpg", eventName: "Beach")
        XCTAssertNil(plain.bucketTimeZoneOffsetSeconds)
        XCTAssertNil(plain.batchID)
    }

    func testPreviewReviewSummaryCountsEveryStatusAndIssue() {
        let items = [
            item("/ready.jpg", status: .ready, issues: []),
            item("/unknown.jpg", status: .ready, issues: [.unknownDate]),
            item("/low.jpg", status: .ready, issues: [.lowConfidenceDate]),
            item("/duplicate.jpg", status: .duplicate, issues: [.duplicate]),
            item("/existing.jpg", status: .alreadyInDestination, issues: [.alreadyInDestination]),
            item("/broken.jpg", status: .hashError, issues: [.hashError]),
        ]

        XCTAssertEqual(items[0].id, "/ready.jpg")
        XCTAssertFalse(items[0].needsAttention)
        XCTAssertTrue(items[1].needsAttention)
        XCTAssertTrue(items[2].needsAttention)
        XCTAssertTrue(items[5].needsAttention)

        let summary = PreviewReviewSummary(items: items)
        XCTAssertEqual(summary.totalCount, 6)
        XCTAssertEqual(summary.readyCount, 3)
        XCTAssertEqual(summary.needsAttentionCount, 3)
        XCTAssertEqual(summary.unknownDateCount, 1)
        XCTAssertEqual(summary.lowConfidenceDateCount, 1)
        XCTAssertEqual(summary.duplicateCount, 1)
        XCTAssertEqual(summary.alreadyInDestinationCount, 1)
        XCTAssertEqual(summary.hashErrorCount, 1)
    }

    func testEventSuggestionsSplitByBucketAndGapAndSuppressGenericFolders() {
        let sourceRoot = "/library/source"
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let candidates = [
            candidate("/library/source/DCIM/a.jpg", root: sourceRoot, date: base, bucket: "2024-04-30"),
            candidate("/library/source/Camera/b.jpg", root: sourceRoot, date: base.addingTimeInterval(60), bucket: "2024-04-30"),
            candidate("/library/source/Beach/c.jpg", root: sourceRoot, date: base.addingTimeInterval(9 * 60 * 60), bucket: "2024-04-30"),
            candidate("/library/source/Beach/d.jpg", root: sourceRoot, date: base.addingTimeInterval(9 * 60 * 60), bucket: "2024-04-30"),
            candidate("/library/source/Zoo/e.jpg", root: sourceRoot, date: base.addingTimeInterval(9 * 60 * 60 + 120), bucket: "2024-04-30"),
            candidate("/library/source/Beta/f.jpg", root: sourceRoot, date: base, bucket: "2024-05-01"),
            candidate("/library/source/Alpha/g.jpg", root: sourceRoot, date: base, bucket: "2024-05-01"),
            candidate("/library/source/root-file.jpg", root: sourceRoot, date: base, bucket: "2024-05-02"),
        ]

        let suggestions = EventSuggestionEngine.suggestions(for: candidates)

        XCTAssertTrue(EventSuggestionEngine.suggestions(for: []).isEmpty)
        XCTAssertEqual(suggestions["/library/source/DCIM/a.jpg"]?.groupID, "2024-04-30-1")
        XCTAssertNil(suggestions["/library/source/DCIM/a.jpg"]?.suggestedName)
        XCTAssertEqual(suggestions["/library/source/DCIM/a.jpg"]?.source, .timeCluster)
        XCTAssertEqual(suggestions["/library/source/DCIM/a.jpg"]?.confidence, .low)

        XCTAssertEqual(suggestions["/library/source/Beach/c.jpg"]?.groupID, "2024-04-30-2")
        XCTAssertEqual(suggestions["/library/source/Beach/c.jpg"]?.suggestedName, "Beach")
        XCTAssertEqual(suggestions["/library/source/Beach/c.jpg"]?.source, .sourceFolder)
        XCTAssertEqual(suggestions["/library/source/Beach/c.jpg"]?.confidence, .medium)

        XCTAssertEqual(suggestions["/library/source/Zoo/e.jpg"]?.groupID, "2024-04-30-2")
        XCTAssertEqual(suggestions["/library/source/Zoo/e.jpg"]?.suggestedName, "Zoo")
        XCTAssertEqual(suggestions["/library/source/Beta/f.jpg"]?.suggestedName, "Beta")
        XCTAssertEqual(suggestions["/library/source/Alpha/g.jpg"]?.suggestedName, "Alpha")
        XCTAssertNil(suggestions["/library/source/root-file.jpg"]?.suggestedName)
    }

    /// A name is offered only to the files that are in that folder
    /// (chronoframe-planning#119).
    func testEventSuggestionsNeverOfferAFolderTheFileIsNotIn() {
        let sourceRoot = "/library/source"
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let candidates = [
            candidate("/library/source/Beach/a.jpg", root: sourceRoot, date: base, bucket: "2023-11-14"),
            candidate("/library/source/Beach/b.jpg", root: sourceRoot, date: base, bucket: "2023-11-14"),
            candidate("/library/source/DCIM/c.jpg", root: sourceRoot, date: base, bucket: "2023-11-14"),
            candidate("/library/source/d.jpg", root: sourceRoot, date: base, bucket: "2023-11-14"),
        ]

        let suggestions = EventSuggestionEngine.suggestions(for: candidates)

        XCTAssertEqual(suggestions["/library/source/Beach/a.jpg"]?.suggestedName, "Beach")
        XCTAssertNil(suggestions["/library/source/DCIM/c.jpg"]?.suggestedName)
        XCTAssertNil(suggestions["/library/source/d.jpg"]?.suggestedName)
        XCTAssertEqual(suggestions["/library/source/d.jpg"]?.source, .timeCluster)
    }

    /// Google Takeout's year folders name no event.
    func testTakeoutYearFoldersAreGenericNames() {
        let sourceRoot = "/library/source"
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let generic = ["Photos from 2019", "photos from 2020", "Fotos von 2019", "Fotos de 2019", "Foto da 2019",
                       "Photos de 2011", "Foto_s van 2018"]
        let named = ["Photos from Grandma", "Photos from 2019 trip", "Fotos von Oma", "Photos de Paris"]
        let candidates = (generic + named).map {
            candidate("/library/source/\($0)/a.jpg", root: sourceRoot, date: base, bucket: "2023-11-14")
        }

        let suggestions = EventSuggestionEngine.suggestions(for: candidates)

        for folder in generic {
            XCTAssertNil(suggestions["/library/source/\(folder)/a.jpg"]?.suggestedName, folder)
        }
        for folder in named {
            XCTAssertEqual(suggestions["/library/source/\(folder)/a.jpg"]?.suggestedName, folder)
        }
    }

    private func item(
        _ path: String,
        status: PreviewReviewStatus,
        issues: [PreviewReviewIssueKind]
    ) -> PreviewReviewItem {
        PreviewReviewItem(
            sourcePath: path,
            identityRawValue: nil,
            resolvedDate: nil,
            dateSource: .unknown,
            dateConfidence: .unknown,
            plannedDestinationPath: nil,
            status: status,
            issues: issues
        )
    }

    private func candidate(
        _ path: String,
        root: String,
        date: Date,
        bucket: String
    ) -> EventSuggestionCandidate {
        EventSuggestionCandidate(
            sourcePath: path,
            sourceRoot: root,
            capturedAt: date,
            dateBucket: bucket
        )
    }
}
