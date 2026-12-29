#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

enum MatchReasonFormatter {
    /// Every function that prints a decimal takes `locale` so the separator
    /// follows the user's language ("1,5 min" in German). Digits and rounding
    /// are unchanged: see `decimal(_:_:locale:)`.
    static func summary(_ annotation: ClusterAnnotation, in cluster: DuplicateCluster? = nil, locale: Locale = .current) -> String {
        if let evidence = annotation.videoEvidence {
            return videoEvidenceSummary(evidence, locale: locale)
        }
        return summary(annotation.matchReason, in: cluster, locale: locale)
    }

    /// `cluster` makes the edited-variant wording media-aware ("same photo" /
    /// "same video"). It defaults to `nil` — when no cluster context is
    /// available the noun falls back to the neutral "item". `videoEvidence`
    /// replaces the vision-distance percentage with frame-agreement copy for
    /// perceptual video clusters.
    static func summary(
        _ reason: MatchReason,
        in cluster: DuplicateCluster? = nil,
        videoEvidence: VideoMatchEvidence? = nil,
        locale: Locale = .current
    ) -> String {
        switch reason.kind {
        case .exactDuplicate:
            return String(localized: "Identical file content", bundle: .module)
        case .burst:
            return burstSummary(reason, locale: locale)
        case .nearDuplicate:
            return nearDuplicateSummary(reason, videoEvidence: videoEvidence, locale: locale)
        case .editedVariant:
            let noun = cluster.map(DeduplicateAccessibilityText.mediaNoun) ?? String(localized: "item", bundle: .module)
            return String(localized: "Edited version of the same \(String(noun))", bundle: .module)
        }
    }

    static func oneLiner(_ annotation: ClusterAnnotation, locale: Locale = .current) -> String {
        if let evidence = annotation.videoEvidence {
            return String(localized: "\(String(evidence.agreeingSamples)) of \(String(evidence.usableSamples)) sampled frames match", bundle: .module)
        }
        let similarity = similarityPercentage(annotation.matchReason)
        switch annotation.matchReason.kind {
        case .exactDuplicate:
            return String(localized: "Exact match", bundle: .module)
        case .burst:
            guard let similarity else {
                if let delta = annotation.matchReason.timeDeltaSeconds {
                    return String(localized: "Possible match, \(String(formattedTimeDelta(delta, locale: locale))) apart — review", bundle: .module)
                }
                return String(localized: "Possible burst match — review", bundle: .module)
            }
            if let delta = annotation.matchReason.timeDeltaSeconds {
                return String(localized: "\(String(similarity)) similar, \(String(formattedTimeDelta(delta, locale: locale))) apart", bundle: .module)
            }
            return String(localized: "\(String(similarity)) similar burst", bundle: .module)
        case .nearDuplicate:
            if let evidence = annotation.videoEvidence {
                return videoFrameOneLiner(evidence)
            }
            guard let similarity else { return unconfirmedSimilarityOneLiner }
            return String(localized: "\(String(similarity)) visually similar", bundle: .module)
        case .editedVariant:
            return String(localized: "Edited variant", bundle: .module)
        }
    }

    static func keeperSummary(_ reason: KeeperReason, locale: Locale = .current) -> String {
        guard !reason.factors.isEmpty else { return String(localized: "Best overall quality", bundle: .module) }
        let parts = reason.factors.map { factorDescription($0, locale: locale) }
        return String(localized: "Kept: ", bundle: .module) + parts.joined(separator: ", ")
    }

    static func warningSummary(_ warning: SafetyWarning, locale: Locale = .current) -> String {
        switch warning {
        case .differentPeople(let delta):
            return String(localized: "Different number of faces detected (±\(String(delta)))", bundle: .module)
        case .differentFraming(let delta):
            return decimal(String(localized: "Different framing (%.0f%% crop difference)", bundle: .module), delta * 100, locale: locale)
        case .largeTimeGap(let seconds):
            return String(localized: "Taken \(String(formattedTimeDelta(seconds, locale: locale))) apart", bundle: .module)
        case .textOverlayDetected:
            return String(localized: "Text overlay detected in one version", bundle: .module)
        case .significantExposureDifference:
            return String(localized: "Significant exposure difference", bundle: .module)
        }
    }

    /// Keep in sync with `DedupeClusterConfidenceFilter.label` — one
    /// confidence vocabulary (Safe / Check / Risky) across badge, filter
    /// tabs, and the "Accept All Safe" bulk action.
    static func confidenceLabel(_ level: ConfidenceLevel) -> String {
        switch level {
        case .high: return String(localized: "Safe", bundle: .module)
        case .medium: return String(localized: "Check", bundle: .module)
        case .low: return String(localized: "Risky", bundle: .module)
        }
    }

    static func videoEvidenceSummary(_ evidence: VideoMatchEvidence, locale: Locale = .current) -> String {
        let frameWord = evidence.usableSamples == 1 ? String(localized: "frame", bundle: .module) : String(localized: "frames", bundle: .module)
        let duration = decimal("%.1f", evidence.durationDeltaSeconds, locale: locale)
        return String(localized: "\(String(evidence.agreeingSamples)) of \(String(evidence.usableSamples)) sampled \(String(frameWord)) agree. Video lengths differ by \(String(duration)) seconds.", bundle: .module)
    }

    // MARK: - Private

    private static func burstSummary(_ reason: MatchReason, locale: Locale) -> String {
        var parts: [String] = []
        if let delta = reason.timeDeltaSeconds {
            parts.append(String(localized: "taken \(String(formattedTimeDelta(delta, locale: locale))) apart", bundle: .module))
        }
        if let similarity = similarityPercentage(reason) {
            parts.append(similarity + String(localized: " visually similar", bundle: .module))
        } else {
            parts.append(unconfirmedSimilarityPhrase)
        }
        return parts.joined(separator: ", ").prefix(1).uppercased() + parts.joined(separator: ", ").dropFirst()
    }

    private static func nearDuplicateSummary(_ reason: MatchReason, videoEvidence: VideoMatchEvidence?, locale: Locale) -> String {
        if let evidence = videoEvidence {
            return videoFrameSummary(evidence, locale: locale)
        }
        guard let pct = similarityPercentage(reason) else {
            if let delta = reason.timeDeltaSeconds {
                return String(localized: "Possible visual match, taken \(String(formattedTimeDelta(delta, locale: locale))) apart — review to confirm", bundle: .module)
            }
            return unconfirmedSimilaritySummary
        }
        if let delta = reason.timeDeltaSeconds {
            return String(localized: "\(String(pct)) visually similar, taken \(String(formattedTimeDelta(delta, locale: locale))) apart", bundle: .module)
        }
        return String(localized: "\(String(pct)) visually similar", bundle: .module)
    }

    private static func videoFrameSummary(_ evidence: VideoMatchEvidence, locale: Locale) -> String {
        let frames = String(localized: "\(String(evidence.agreeingSamples)) of \(String(evidence.usableSamples)) sample frames matched", bundle: .module)
        if evidence.durationDeltaSeconds >= 0.1 {
            return String(localized: "\(String(frames)) · \(String(secondsText(evidence.durationDeltaSeconds, fractionDigits: 1, locale: locale))) duration difference", bundle: .module)
        }
        return frames
    }

    private static func videoFrameOneLiner(_ evidence: VideoMatchEvidence) -> String {
        String(localized: "\(String(evidence.agreeingSamples))/\(String(evidence.usableSamples)) frames match", bundle: .module)
    }

    /// dHash-only clusters reach the UI with no `averageVisionDistance`
    /// (`ClusterAnnotator.buildMatchReason` leaves it nil when no pairwise
    /// match supplied a Vision distance), so there is no similarity figure to
    /// report. Those clusters are review-only by design; the copy says the
    /// match is unconfirmed instead of inventing or placeholdering a number.
    private static var unconfirmedSimilaritySummary: String {
        String(localized: "Possible visual match — review to confirm", bundle: .module)
    }
    private static var unconfirmedSimilarityPhrase: String {
        String(localized: "possible visual match — review to confirm", bundle: .module)
    }
    private static var unconfirmedSimilarityOneLiner: String {
        String(localized: "Possible match — review", bundle: .module)
    }

    private static func similarityPercentage(_ reason: MatchReason) -> String? {
        guard let dist = reason.averageVisionDistance else { return nil }
        let pct = Int(round((1.0 - dist) * 100))
        return "\(pct)%"
    }

    private static func formattedTimeDelta(_ seconds: TimeInterval, locale: Locale) -> String {
        let abs = Swift.abs(seconds)
        if abs < 2 { return String(localized: "< 1s", bundle: .module) }
        // Each unit rounds to the nearest; a value that rounds up to the next
        // unit reads in that unit ("1 day", not "24.0 hr").
        func stays(_ value: Double, below limit: Double) -> Bool {
            (Double(String(format: "%.1f", value)) ?? value) < limit
        }
        if abs.rounded() < 60 { return secondsText(abs, fractionDigits: 0, locale: locale) }
        if stays(abs / 60, below: 60) { return decimal(String(localized: "%.1f min", bundle: .module), abs / 60, locale: locale) }
        if stays(abs / 3600, below: 24) { return decimal(String(localized: "%.1f hr", bundle: .module), abs / 3600, locale: locale) }
        // Longer gaps count whole days, months or years.
        let secondsPerYear = 365.25 * secondsPerDay
        let secondsPerMonth = secondsPerYear / 12
        let days = max(1, (abs / secondsPerDay).rounded())
        if days * secondsPerDay < secondsPerMonth { return PluralPhrases.days(Int(days)) }
        let months = max(1, (abs / secondsPerMonth).rounded())
        if months < 12 { return PluralPhrases.months(Int(months)) }
        return PluralPhrases.years(Int(max(1, (abs / secondsPerYear).rounded())))
    }

    private static let secondsPerDay: TimeInterval = 86_400

    /// "12s" / "1.5s": the number is formatted here and the unit comes from the
    /// shared `%@s` template ("12 s" in German).
    private static func secondsText(_ value: Double, fractionDigits: Int, locale: Locale) -> String {
        let number = decimal("%.\(fractionDigits)f", value, locale: locale)
        return String(localized: "\(String(number))s", bundle: .module)
    }

    /// Fills the first `%.Nf` in `template` (and turns `%%` into `%`).
    ///
    /// The digits come from printf, exactly as before, so English output and
    /// rounding are unchanged; only the decimal separator is swapped for the
    /// locale's. `String(format:locale:)` is not used because it also adds
    /// grouping separators and rounds some halves differently from printf
    /// (0.35 gives "0,4", not "0,3").
    static func decimal(_ template: String, _ value: Double, locale: Locale) -> String {
        guard let range = template.range(of: #"%\.\d+f"#, options: .regularExpression) else {
            return template.replacingOccurrences(of: "%%", with: "%")
        }
        var digits = String(format: String(template[range]), value)
        if let separator = locale.decimalSeparator, separator != "." {
            digits = digits.replacingOccurrences(of: ".", with: separator)
        }
        var filled = template
        filled.replaceSubrange(range, with: digits)
        return filled.replacingOccurrences(of: "%%", with: "%")
    }

    private static func factorDescription(_ factor: KeeperFactor, locale: Locale) -> String {
        switch factor {
        case .sharperFaces(let delta):
            return decimal(String(localized: "sharper faces (+%.1f)", bundle: .module), delta, locale: locale)
        case .higherResolution(let factor):
            return decimal(String(localized: "%.1f× resolution", bundle: .module), factor, locale: locale)
        case .isRaw:
            return String(localized: "RAW format", bundle: .module)
        case .largerFile(let delta):
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            return String(localized: "larger file (+\(String(formatter.string(fromByteCount: delta))))", bundle: .module)
        case .betterSharpness(let delta):
            return decimal(String(localized: "sharper (+%.2f)", bundle: .module), delta, locale: locale)
        case .eyesOpen:
            return String(localized: "eyes open", bundle: .module)
        case .betterExpression(let delta):
            return decimal(String(localized: "better expression (+%.1f)", bundle: .module), delta, locale: locale)
        case .betterOverallQuality(let delta):
            return decimal(String(localized: "better quality (+%.2f)", bundle: .module), delta, locale: locale)
        }
    }
}
