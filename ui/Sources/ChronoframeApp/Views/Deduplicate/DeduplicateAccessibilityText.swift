import Foundation
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif

/// Composes the spoken VoiceOver descriptions for deduplicate review surfaces —
/// cluster rows, rapid-triage cards, and member thumbnails.
///
/// Kept as pure functions (no view state) so the wording and throttling can be
/// unit-tested without a running UI. Confidence is always spoken with the plain
/// "high / medium / low" vocabulary (not the "Safe / Check / Risky" UI
/// shorthand) so it reads consistently across surfaces.
enum DeduplicateAccessibilityText {
    // MARK: - Media-aware nouns

    /// Singular media noun ("photo" / "video" / "item") for a cluster — media-aware
    /// so exact-video review never mislabels clips as photos. Clusters are
    /// homogeneous in practice (a photo and a video can't be byte-identical), but
    /// a mixed cluster falls back to the neutral "item".
    static func mediaNoun(_ cluster: DuplicateCluster) -> String {
        if cluster.members.allSatisfy({ $0.mediaKind == .video }) { return String(localized: "video", bundle: .module) }
        if cluster.members.contains(where: { $0.mediaKind == .video }) { return String(localized: "item", bundle: .module) }
        return String(localized: "photo", bundle: .module)
    }

    /// Plural form of `mediaNoun(_:)` — "photos" / "videos" / "items".
    static func pluralMediaNoun(_ cluster: DuplicateCluster) -> String {
        if cluster.members.allSatisfy({ $0.mediaKind == .video }) { return String(localized: "videos", bundle: .module) }
        if cluster.members.contains(where: { $0.mediaKind == .video }) { return String(localized: "items", bundle: .module) }
        return String(localized: "photos", bundle: .module)
    }

    /// Singular media noun for a single member ("photo" / "video"). A lone member
    /// is never mixed, so the noun follows its own `mediaKind`.
    static func mediaNoun(_ member: PhotoCandidate) -> String {
        member.mediaKind == .video ? String(localized: "video", bundle: .module) : String(localized: "photo", bundle: .module)
    }

    /// "this photo" / "this video" — for hints and actions that refer to one
    /// focused member.
    static func thisMediaPhrase(_ member: PhotoCandidate) -> String {
        String(localized: "this \(String(mediaNoun(member)))", bundle: .module)
    }

    /// "3 photos" / "2 videos" / "4 items" — media-aware count phrase used by the
    /// cluster list count and the VoiceOver row/card labels.
    static func memberCountPhrase(_ cluster: DuplicateCluster) -> String {
        let count = cluster.members.count
        return "\(count) \(count == 1 ? mediaNoun(cluster) : pluralMediaNoun(cluster))"
    }

    // MARK: - Media-aware composed labels

    /// Container label for the rapid-triage member strip — "Photos in this group"
    /// / "Videos in this group" / "Items in this group".
    static func membersInGroupLabel(_ cluster: DuplicateCluster) -> String {
        String(localized: "\(String(pluralMediaNoun(cluster).capitalized)) in this group", bundle: .module)
    }

    /// Spoken names of the review lanes' two "Quick Review" buttons, which open different groups.
    /// Each starts with the visible title so Voice Control still matches it.
    static var quickReviewNearlyIdenticalLabel: String {
        String(localized: "Quick Review, nearly identical groups", bundle: .module)
    }

    static var quickReviewLookAlikeLabel: String {
        String(localized: "Quick Review, look-alike groups", bundle: .module)
    }

    /// Pointer-hover help for the cluster row's keep-all action.
    static func keepAllHelp(_ cluster: DuplicateCluster) -> String {
        String(localized: "Keep all \(String(pluralMediaNoun(cluster))) in this group", bundle: .module)
    }

    /// Pointer-hover help for the cluster row's delete-all action.
    static func deleteAllHelp(_ cluster: DuplicateCluster) -> String {
        String(localized: "Delete all \(String(pluralMediaNoun(cluster))) in this group", bundle: .module)
    }

    /// VoiceOver hint for a comparison-pane thumbnail — "Selects this photo for
    /// keyboard keep or delete actions".
    static func selectsForKeyboardActionsHint(_ member: PhotoCandidate) -> String {
        String(localized: "Selects \(String(thisMediaPhrase(member))) for keyboard keep or delete actions", bundle: .module)
    }

    /// VoiceOver hint for a member thumbnail in the detail strip.
    static func selectsForComparisonHint(_ member: PhotoCandidate) -> String {
        String(localized: "Selects \(String(thisMediaPhrase(member))) for comparison and decision review", bundle: .module)
    }

    /// VoiceOver label for the large preview pane — "Selected photo preview" /
    /// "Selected video preview".
    static func selectedPreviewLabel(_ cluster: DuplicateCluster) -> String {
        String(localized: "Selected \(String(mediaNoun(cluster))) preview", bundle: .module)
    }

    /// VoiceOver label for the metadata panel — "Photo details" / "Video details".
    static func detailsLabel(_ member: PhotoCandidate) -> String {
        String(localized: "\(String(mediaNoun(member).capitalized)) details", bundle: .module)
    }

    /// VoiceOver custom-action name for focusing a member — "Focus photo" /
    /// "Focus video".
    static func focusActionName(_ member: PhotoCandidate) -> String {
        String(localized: "Focus \(String(mediaNoun(member)))", bundle: .module)
    }

    /// Edited-variant warning headline — "These photos may be intentionally
    /// different".
    static func intentionallyDifferentNote(_ cluster: DuplicateCluster) -> String {
        String(localized: "These \(String(pluralMediaNoun(cluster))) may be intentionally different", bundle: .module)
    }

    static func confidenceLabel(_ level: ConfidenceLevel?) -> String {
        switch level ?? .medium {
        case .high: return String(localized: "high", bundle: .module)
        case .medium: return String(localized: "medium", bundle: .module)
        case .low: return String(localized: "low", bundle: .module)
        }
    }

    /// `isSuggestedKeeper` is the review's own answer (`DeduplicateSessionStore.isSuggestedKeeper`),
    /// so VoiceOver names the file the star is on.
    static func suggestedKeeperName(
        in cluster: DuplicateCluster,
        isSuggestedKeeper: (PhotoCandidate) -> Bool
    ) -> String? {
        guard let keeper = cluster.members.first(where: isSuggestedKeeper) else {
            return nil
        }
        return AccessibilityPathFormatter.formatFilename(URL(fileURLWithPath: keeper.path).lastPathComponent)
    }

    static func clusterRowLabel(
        cluster: DuplicateCluster,
        isSuggestedKeeper: (PhotoCandidate) -> Bool
    ) -> String {
        var parts: [String] = [
            String(localized: "\(AppLocalization.string(cluster.kind.title)) group", bundle: .module),
            memberCountPhrase(cluster),
            String(localized: "\(String(confidenceLabel(cluster.annotation?.confidence))) confidence", bundle: .module)
        ]
        if let keeper = suggestedKeeperName(in: cluster, isSuggestedKeeper: isSuggestedKeeper) {
            parts.append(String(localized: "suggested keeper \(String(keeper))", bundle: .module))
        }
        if let annotation = cluster.annotation, annotation.videoEvidence != nil {
            parts.append(MatchReasonFormatter.oneLiner(annotation))
        }
        if let rationale = keeperRationale(cluster.annotation?.keeperReason) {
            parts.append(rationale)
        }
        if !(cluster.annotation?.warnings.isEmpty ?? true) {
            parts.append(String(localized: "needs careful review", bundle: .module))
        }
        return parts.joined(separator: ", ")
    }

    static func clusterRowValue(
        cluster: DuplicateCluster,
        isApproved: Bool,
        recoverableBytes: Int64
    ) -> String {
        let reviewState = isApproved ? String(localized: "Reviewed", bundle: .module) : String(localized: "Suggested, not reviewed", bundle: .module)
        return "\(reviewState). \(reclaimableSummary(cluster: cluster, recoverableBytes: recoverableBytes))"
    }

    static func rapidTriageLabel(
        cluster: DuplicateCluster,
        currentIndex: Int,
        totalCount: Int,
        isSuggestedKeeper: (PhotoCandidate) -> Bool
    ) -> String {
        var parts = [
            String(localized: "Group \(String(currentIndex + 1)) of \(String(totalCount))", bundle: .module),
            memberCountPhrase(cluster),
            String(localized: "\(String(confidenceLabel(cluster.annotation?.confidence))) confidence", bundle: .module)
        ]
        if let keeper = suggestedKeeperName(in: cluster, isSuggestedKeeper: isSuggestedKeeper) {
            parts.append(String(localized: "suggested keeper \(String(keeper))", bundle: .module))
        }
        if let annotation = cluster.annotation, annotation.videoEvidence != nil {
            parts.append(MatchReasonFormatter.oneLiner(annotation))
        }
        if let rationale = keeperRationale(cluster.annotation?.keeperReason) {
            parts.append(rationale)
        }
        // A brief "needs careful review" flag here, matching the cluster row.
        // The specific warning text is carried by the visible warning banner
        // (which VoiceOver also reads), so repeating the full summary in this
        // composed label would announce it twice.
        if !(cluster.annotation?.warnings.isEmpty ?? true) {
            parts.append(String(localized: "needs careful review", bundle: .module))
        }
        return parts.joined(separator: ", ")
    }

    static func rapidTriageValue(cluster: DuplicateCluster, reclaimableBytes: Int64) -> String {
        // At zero the header shows no figure, so none is spoken either.
        guard reclaimableBytes > 0 else {
            return cluster.annotation.map { MatchReasonFormatter.oneLiner($0) } ?? ""
        }
        return reclaimableSummary(cluster: cluster, recoverableBytes: reclaimableBytes)
    }

    /// `protectedFolderName` is non-nil for a member inside a protected folder: the label then ends
    /// with "Protected folder <name>, will be kept" (an empty name reads the plain phrase). The lock
    /// badge on the thumbnail is decorative; this is how VoiceOver learns of it.
    static func memberLabel(
        member: PhotoCandidate,
        isSuggestedKeeper: Bool,
        keeperReason: KeeperReason? = nil,
        protectedFolderName: String? = nil
    ) -> String {
        let name = AccessibilityPathFormatter.formatFilename(URL(fileURLWithPath: member.path).lastPathComponent)
        let base: String
        if !isSuggestedKeeper {
            base = name
        } else if let rationale = keeperRationale(keeperReason) {
            base = String(localized: "\(String(name)), suggested keeper, \(String(rationale))", bundle: .module)
        } else {
            base = String(localized: "\(String(name)), suggested keeper", bundle: .module)
        }
        guard let protectedFolderName else { return base }
        return "\(base), \(protectedFolderPhrase(named: protectedFolderName))"
    }

    /// "Protected folder Albums, will be kept"; the plain "Protected folder, will be kept" when
    /// there is no name to speak. A `%@` template filled after the lookup, never an interpolated sentence.
    static func protectedFolderPhrase(named folderName: String) -> String {
        guard !folderName.isEmpty else {
            return String(localized: "Protected folder, will be kept", bundle: .module)
        }
        return AppLocalization.format("Protected folder %@, will be kept", folderName, bundle: .module)
    }

    /// The name of the protected folder that covers a file, for the spoken label ("Albums" for a file
    /// in `/…/Albums/2019/a.jpg` when `/…/Albums` is the protected folder). `matchedFolder` is the
    /// protected entry itself, never the file's own parent; nil, for a member kept only because its
    /// partner or sidecar is protected, reads the plain phrase.
    static func protectedFolderName(matchedFolder: String?) -> String {
        guard let matchedFolder else { return "" }
        return URL(fileURLWithPath: matchedFolder).lastPathComponent
    }

    static func memberValue(
        decision: DedupeDecision,
        isFocused: Bool,
        confidence: ConfidenceLevel?
    ) -> String {
        var parts = [decision == .keep ? String(localized: "Marked keep", bundle: .module) : String(localized: "Marked delete", bundle: .module)]
        if isFocused {
            parts.append(String(localized: "selected", bundle: .module))
        }
        if let confidence {
            // Use the same plain high/medium/low vocabulary as the cluster-row
            // and rapid-triage labels, so VoiceOver speaks one consistent term
            // for confidence (not the "Auto/Review/Careful" UI shorthand).
            parts.append(String(localized: "\(String(confidenceLabel(confidence))) confidence group", bundle: .module))
        }
        return parts.joined(separator: ", ")
    }

    static func photoPreviewDetail(
        member: PhotoCandidate,
        decision: DedupeDecision,
        isSuggestedKeeper: Bool,
        confidence: ConfidenceLevel?,
        keeperReason: KeeperReason?
    ) -> String {
        let name = AccessibilityPathFormatter.formatFilename(URL(fileURLWithPath: member.path).lastPathComponent)
        var parts = [decision == .keep ? String(localized: "Marked keep", bundle: .module) : String(localized: "Marked delete", bundle: .module)]
        if isSuggestedKeeper {
            if let rationale = keeperRationale(keeperReason) {
                parts.append(String(localized: "suggested keeper, \(String(rationale))", bundle: .module))
            } else {
                parts.append(String(localized: "suggested keeper", bundle: .module))
            }
        }
        if let confidence {
            parts.append(String(localized: "\(String(confidenceLabel(confidence))) confidence group", bundle: .module))
        }
        parts.append(name)
        return parts.joined(separator: ", ")
    }

    private static func reclaimableSummary(
        cluster: DuplicateCluster,
        recoverableBytes: Int64
    ) -> String {
        let bytes = DeduplicateByteCount.string(recoverableBytes)
        if let annotation = cluster.annotation {
            return String(localized: "\(String(bytes)) reclaimable. \(String(MatchReasonFormatter.oneLiner(annotation)))", bundle: .module)
        }
        return String(localized: "\(String(bytes)) reclaimable.", bundle: .module)
    }

    static func keeperRationale(_ reason: KeeperReason?) -> String? {
        guard let reason, !reason.factors.isEmpty else { return nil }
        let summary = MatchReasonFormatter.keeperSummary(reason)
        if summary.hasPrefix(String(localized: "Kept: ", bundle: .module)) {
            return String(localized: "because ", bundle: .module) + summary.dropFirst(String(localized: "Kept: ", bundle: .module).count)
        }
        return summary
    }

    // MARK: - Status surface

    /// Composes the full-screen deduplicate status surface (scanning, completed,
    /// reverted, failed, …) into a single spoken announcement. The decorative
    /// state icon is hidden from VoiceOver — the status meaning lives in the
    /// title and message — so without this the surface would otherwise read as
    /// the SF Symbol name plus several separate text fragments.
    static func statusLabel(
        title: String,
        detail: String?,
        message: String?,
        warning: String?
    ) -> String {
        [title, detail, message, warning]
            .compactMap { piece -> String? in
                guard let piece else { return nil }
                let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                // Drop a trailing period so joining with ". " can't double it.
                return trimmed.hasSuffix(".") ? String(trimmed.dropLast()) : trimmed
            }
            .joined(separator: ". ")
    }
}
