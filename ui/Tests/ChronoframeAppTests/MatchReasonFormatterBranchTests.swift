import ChronoframeCore
import XCTest
@testable import ChronoframeApp

/// Exercises the `MatchReasonFormatter` branches the existing
/// `DeduplicateStatusViewTests` case does not reach: the non-burst `summary`
/// and `oneLiner` paths, the empty-keeper fallback, every `SafetyWarning`
/// variant, and the time-delta formatting tiers (< 1s / seconds / minutes /
/// hours). Pure string formatting; no rendering.
final class MatchReasonFormatterBranchTests: XCTestCase {
    func testNearDuplicateSummaryReportsSimilarityWithAndWithoutTimeDelta() {
        let withDelta = MatchReason(timeDeltaSeconds: 45, averageVisionDistance: 0.1, kind: .nearDuplicate)
        XCTAssertEqual(MatchReasonFormatter.summary(withDelta), "90% visually similar, taken 45s apart")

        let withoutDelta = MatchReason(averageVisionDistance: 0.1, kind: .nearDuplicate)
        XCTAssertEqual(MatchReasonFormatter.summary(withoutDelta), "90% visually similar")
    }

    /// dHash-only clusters carry no Vision confirmation
    /// (`ClusterAnnotator.buildMatchReason` leaves `averageVisionDistance` nil
    /// when no pairwise match supplied one), so there is no similarity figure
    /// to show. The wording must say the match is unconfirmed and needs
    /// review rather than printing a placeholder percentage.
    // AGENTS-INVARIANT: 6
    func testUnconfirmedSimilarityDescribesReviewInsteadOfAPercentage() {
        let noDistance = MatchReason(kind: .nearDuplicate)
        XCTAssertEqual(
            MatchReasonFormatter.summary(noDistance),
            "Possible visual match — review to confirm"
        )

        let withDelta = MatchReason(timeDeltaSeconds: 45, kind: .nearDuplicate)
        XCTAssertEqual(
            MatchReasonFormatter.summary(withDelta),
            "Possible visual match, taken 45s apart — review to confirm"
        )

        let burst = MatchReason(timeDeltaSeconds: 12, kind: .burst)
        XCTAssertEqual(
            MatchReasonFormatter.summary(burst),
            "Taken 12s apart, possible visual match — review to confirm"
        )

        for text in [
            MatchReasonFormatter.summary(noDistance),
            MatchReasonFormatter.summary(withDelta),
            MatchReasonFormatter.summary(burst),
            MatchReasonFormatter.oneLiner(ClusterAnnotation(confidence: .low, matchReason: noDistance)),
            MatchReasonFormatter.oneLiner(ClusterAnnotation(confidence: .low, matchReason: withDelta)),
            MatchReasonFormatter.oneLiner(ClusterAnnotation(confidence: .low, matchReason: burst)),
        ] {
            XCTAssertFalse(text.contains("~"), "Unconfirmed similarity leaked a placeholder: \(text)")
            XCTAssertFalse(text.contains("%"), "Unconfirmed similarity invented a percentage: \(text)")
        }
    }

    // AGENTS-INVARIANT: 6
    func testUnconfirmedSimilarityOneLinersStayShortAndNumberFree() {
        XCTAssertEqual(
            MatchReasonFormatter.oneLiner(ClusterAnnotation(
                confidence: .low,
                matchReason: MatchReason(kind: .nearDuplicate)
            )),
            "Possible match — review"
        )
        XCTAssertEqual(
            MatchReasonFormatter.oneLiner(ClusterAnnotation(
                confidence: .low,
                matchReason: MatchReason(kind: .burst)
            )),
            "Possible burst match — review"
        )
        XCTAssertEqual(
            MatchReasonFormatter.oneLiner(ClusterAnnotation(
                confidence: .low,
                matchReason: MatchReason(timeDeltaSeconds: 12, kind: .burst)
            )),
            "Possible match, 12s apart — review"
        )
    }

    func testVideoEvidenceUsesConcreteFrameAgreementCopy() {
        let evidence = VideoMatchEvidence(
            usableSamples: 5,
            agreeingSamples: 4,
            medianHammingDistance: 3,
            durationDeltaSeconds: 0.4,
            visionCorroborated: false
        )
        let annotation = ClusterAnnotation(
            confidence: .medium,
            matchReason: MatchReason(kind: .nearDuplicate),
            videoEvidence: evidence
        )

        XCTAssertEqual(MatchReasonFormatter.oneLiner(annotation), "4 of 5 sampled frames match")
        XCTAssertEqual(
            MatchReasonFormatter.summary(annotation),
            "4 of 5 sampled frames agree. Video lengths differ by 0.4 seconds."
        )
    }

    func testOneLinerCoversEveryClusterKind() {
        XCTAssertEqual(
            MatchReasonFormatter.oneLiner(annotation(.exactDuplicate, distance: 0.0)),
            "Exact match"
        )
        XCTAssertEqual(
            MatchReasonFormatter.oneLiner(annotation(.editedVariant, distance: 0.2)),
            "Edited variant"
        )
        XCTAssertEqual(
            MatchReasonFormatter.oneLiner(annotation(.nearDuplicate, distance: 0.15)),
            "85% visually similar"
        )
    }

    func testOneLinerBurstOmitsDeltaWhenAbsent() {
        XCTAssertEqual(
            MatchReasonFormatter.oneLiner(annotation(.burst, distance: 0.1, timeDelta: nil)),
            "90% similar burst"
        )
    }

    func testKeeperSummaryFallsBackWhenNoFactors() {
        XCTAssertEqual(MatchReasonFormatter.keeperSummary(KeeperReason()), "Best overall quality")
    }

    func testKeeperSummaryDescribesResolutionRawAndSharpnessFactors() {
        let summary = MatchReasonFormatter.keeperSummary(KeeperReason(factors: [
            .higherResolution(factor: 2.0),
            .isRaw,
            .sharperFaces(delta: 1.5),
        ]))
        XCTAssertEqual(summary, "Kept: 2.0× resolution, RAW format, sharper faces (+1.5)")
    }

    func testWarningSummaryCoversAllVariants() {
        XCTAssertEqual(
            MatchReasonFormatter.warningSummary(.differentPeople(faceCountDelta: 2)),
            "Different number of faces detected (±2)"
        )
        XCTAssertEqual(
            MatchReasonFormatter.warningSummary(.textOverlayDetected),
            "Text overlay detected in one version"
        )
        XCTAssertEqual(
            MatchReasonFormatter.warningSummary(.significantExposureDifference),
            "Significant exposure difference"
        )
    }

    func testWarningSummaryTimeDeltaTiers() {
        XCTAssertEqual(MatchReasonFormatter.warningSummary(.largeTimeGap(seconds: 1)), "Taken < 1s apart")
        XCTAssertEqual(MatchReasonFormatter.warningSummary(.largeTimeGap(seconds: 30)), "Taken 30s apart")
        XCTAssertEqual(MatchReasonFormatter.warningSummary(.largeTimeGap(seconds: 7200)), "Taken 2.0 hr apart")
    }

    // MARK: - Locale

    private let english = Locale(identifier: "en_US")
    private let german = Locale(identifier: "de_DE")

    /// The decimal separator follows the locale; English output is the printf
    /// text it always was.
    func testTimeDeltaDecimalsFollowTheLocale() {
        let burst = annotation(.burst, distance: 0.1, timeDelta: 90)
        XCTAssertEqual(MatchReasonFormatter.oneLiner(burst, locale: english), "90% similar, 1.5 min apart")
        XCTAssertEqual(MatchReasonFormatter.oneLiner(burst, locale: german), "90% similar, 1,5 min apart")

        let hours = MatchReason(timeDeltaSeconds: 7200, averageVisionDistance: 0.1, kind: .nearDuplicate)
        XCTAssertEqual(MatchReasonFormatter.summary(hours, locale: english), "90% visually similar, taken 2.0 hr apart")
        XCTAssertEqual(MatchReasonFormatter.summary(hours, locale: german), "90% visually similar, taken 2,0 hr apart")

        // Whole seconds carry no separator, so both locales agree.
        let seconds = MatchReason(timeDeltaSeconds: 45, averageVisionDistance: 0.1, kind: .nearDuplicate)
        XCTAssertEqual(MatchReasonFormatter.summary(seconds, locale: german), "90% visually similar, taken 45s apart")
        XCTAssertEqual(MatchReasonFormatter.warningSummary(.largeTimeGap(seconds: 7200), locale: german), "Taken 2,0 hr apart")
        XCTAssertEqual(MatchReasonFormatter.warningSummary(.largeTimeGap(seconds: 7200), locale: english), "Taken 2.0 hr apart")
    }

    func testVideoDurationDecimalsFollowTheLocale() {
        let evidence = VideoMatchEvidence(
            usableSamples: 5,
            agreeingSamples: 4,
            medianHammingDistance: 3,
            durationDeltaSeconds: 1.5,
            visionCorroborated: false
        )
        XCTAssertEqual(
            MatchReasonFormatter.videoEvidenceSummary(evidence, locale: english),
            "4 of 5 sampled frames agree. Video lengths differ by 1.5 seconds."
        )
        XCTAssertEqual(
            MatchReasonFormatter.videoEvidenceSummary(evidence, locale: german),
            "4 of 5 sampled frames agree. Video lengths differ by 1,5 seconds."
        )
        let reason = MatchReason(kind: .nearDuplicate)
        XCTAssertEqual(
            MatchReasonFormatter.summary(reason, videoEvidence: evidence, locale: english),
            "4 of 5 sample frames matched · 1.5s duration difference"
        )
        XCTAssertEqual(
            MatchReasonFormatter.summary(reason, videoEvidence: evidence, locale: german),
            "4 of 5 sample frames matched · 1,5s duration difference"
        )
    }

    func testKeeperFactorDecimalsFollowTheLocale() {
        let reason = KeeperReason(factors: [
            .sharperFaces(delta: 1.5),
            .higherResolution(factor: 2.5),
            .betterSharpness(delta: 0.25),
            .betterExpression(delta: 0.5),
            .betterOverallQuality(delta: 0.75),
        ])
        XCTAssertEqual(
            MatchReasonFormatter.keeperSummary(reason, locale: english),
            "Kept: sharper faces (+1.5), 2.5× resolution, sharper (+0.25), better expression (+0.5), better quality (+0.75)"
        )
        XCTAssertEqual(
            MatchReasonFormatter.keeperSummary(reason, locale: german),
            "Kept: sharper faces (+1,5), 2,5× resolution, sharper (+0,25), better expression (+0,5), better quality (+0,75)"
        )
    }

    func testFramingWarningKeepsItsPercentSign() {
        XCTAssertEqual(
            MatchReasonFormatter.warningSummary(.differentFraming(cropDelta: 0.4), locale: german),
            "Different framing (40% crop difference)"
        )
    }

    /// printf digits, locale separator, no grouping: the English text is what
    /// `String(format:)` always printed.
    func testDecimalHelperKeepsPrintfDigitsAndAddsNoGrouping() {
        XCTAssertEqual(MatchReasonFormatter.decimal("%.1f hr", 1234.5, locale: english), "1234.5 hr")
        XCTAssertEqual(MatchReasonFormatter.decimal("%.1f hr", 1234.5, locale: german), "1234,5 hr")
        // printf rounds 0.35 down (the double is just under it); ICU would give 0.4.
        XCTAssertEqual(MatchReasonFormatter.decimal("%.1f", 0.35, locale: german), "0,3")
        XCTAssertEqual(MatchReasonFormatter.decimal("%.0fs", 12, locale: german), "12s")
    }

    func testGermanUnitTemplatesKeepTheirPlaceholdersAndGetGermanUnits() throws {
        let de = try germanAppBundle()
        // Seconds share one `%@s` template: "12s" in English, "12 s" in German.
        XCTAssertEqual(AppLocalization.format("%@s", MatchReasonFormatter.decimal("%.0f", 12, locale: german), bundle: de), "12 s")
        XCTAssertEqual(AppLocalization.format("%@s", MatchReasonFormatter.decimal("%.1f", 1.5, locale: german), bundle: de), "1,5 s")
        XCTAssertEqual(
            MatchReasonFormatter.decimal(AppLocalization.string("%.1f min", bundle: de), 1.5, locale: german),
            "1,5 Min."
        )
        XCTAssertEqual(
            MatchReasonFormatter.decimal(AppLocalization.string("%.1f hr", bundle: de), 2, locale: german),
            "2,0 Std."
        )
    }

    // MARK: - Helpers

    // MARK: - Helpers

    private func annotation(
        _ kind: ClusterKind,
        distance: Double,
        timeDelta: TimeInterval? = 12
    ) -> ClusterAnnotation {
        ClusterAnnotation(
            matchReason: MatchReason(
                timeDeltaSeconds: timeDelta,
                averageVisionDistance: distance,
                kind: kind
            )
        )
    }
}
