#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import SwiftUI

/// Three lanes over the review list: groups that are identical copies,
/// groups that are nearly identical (both "safe"), and groups that need a
/// look ("check"). A pure view over the store's clusters; it decides nothing
/// about what is accepted.
///
/// A group counts as safe only when `DeduplicationPlanner.isAutomaticCommitEligible`
/// says so, so a high-confidence group the planner refuses to auto-select
/// (for example a perceptual video match) lands in the check lane.
struct DeduplicateReviewLanes: Equatable {
    /// Eligible and not yet reviewed: `identicalGroupCount + nearlyIdenticalGroupCount`.
    let safeGroupCount: Int
    /// Not eligible and not yet reviewed.
    let checkGroupCount: Int
    let reviewedGroupCount: Int
    /// Eligible, not yet reviewed, and every member is the same file byte for byte.
    let identicalGroupCount: Int
    /// Eligible, not yet reviewed, and the files differ.
    let nearlyIdenticalGroupCount: Int
    /// True for the three-lane initializer, whose compact text names the lanes.
    private let namesLanes: Bool

    init(
        clusters: [DuplicateCluster],
        reviewedIDs: Set<DuplicateCluster.ID>,
        isEligible: (DuplicateCluster) -> Bool = DeduplicationPlanner.isAutomaticCommitEligible
    ) {
        var safe = 0
        var check = 0
        var reviewed = 0
        for cluster in clusters {
            if reviewedIDs.contains(cluster.id) {
                reviewed += 1
            } else if isEligible(cluster) {
                safe += 1
            } else {
                check += 1
            }
        }
        safeGroupCount = safe
        checkGroupCount = check
        reviewedGroupCount = reviewed
        // Without a lane the files are not known to be identical, so a safe group is
        // counted as nearly identical (fail closed).
        identicalGroupCount = 0
        nearlyIdenticalGroupCount = safe
        namesLanes = false
    }

    /// The three-lane initializer. A group is safe only if the planner would auto-select
    /// it and `lane` places it in a safe lane; anything else is a group to check.
    init(
        clusters: [DuplicateCluster],
        reviewedIDs: Set<DuplicateCluster.ID>,
        lane: (DuplicateCluster) -> DeduplicateReviewLane
    ) {
        var identical = 0
        var nearlyIdentical = 0
        var check = 0
        var reviewed = 0
        for cluster in clusters {
            if reviewedIDs.contains(cluster.id) {
                reviewed += 1
            } else if !DeduplicationPlanner.isAutomaticCommitEligible(cluster) {
                check += 1
            } else {
                switch lane(cluster) {
                case .identical: identical += 1
                case .nearlyIdentical: nearlyIdentical += 1
                case .lookAtEach: check += 1
                }
            }
        }
        identicalGroupCount = identical
        nearlyIdenticalGroupCount = nearlyIdentical
        safeGroupCount = identical + nearlyIdentical
        checkGroupCount = check
        reviewedGroupCount = reviewed
        namesLanes = true
    }

    /// The promise under the rows. Worded as what is certainly true (D-FRX-11).
    static let promiseLine = "Chronoframe always suggests keeping one photo in every group."

    /// First row. Carries what accepting it would move, from the store's lane summary.
    func identicalText(files: Int, bytes: Int64) -> String? {
        guard identicalGroupCount > 0 else { return nil }
        let fileText = files == 1
            ? String(localized: "1 file", bundle: .module)
            : String(localized: "\(files.formatted()) files", bundle: .module)
        let byteText = Self.byteCountFormatter.string(fromByteCount: bytes)
        if identicalGroupCount == 1 {
            return String(localized: "1 safe group is identical copies. Accept it now: \(fileText), \(byteText).", bundle: .module)
        }
        return String(localized: "\(identicalGroupCount.formatted()) safe groups are identical copies. Accept them together: \(fileText), \(byteText).", bundle: .module)
    }

    /// Second row.
    var nearlyIdenticalText: String? {
        switch nearlyIdenticalGroupCount {
        case ..<1: return nil
        case 1: return String(localized: "1 safe group is nearly identical. Look through it quickly.", bundle: .module)
        default: return String(localized: "\(nearlyIdenticalGroupCount.formatted()) safe groups are nearly identical. Look through them quickly.", bundle: .module)
        }
    }

    private static var byteCountFormatter: ByteCountFormatter {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter
    }

    var safeText: String? {
        switch safeGroupCount {
        case ..<1: return nil
        case 1: return String(localized: "1 group is a safe match. Accept it now.", bundle: .module)
        default: return String(localized: "\(safeGroupCount.formatted()) groups are safe matches. Accept them together.", bundle: .module)
        }
    }

    var checkText: String? {
        switch checkGroupCount {
        case ..<1: return nil
        case 1: return String(localized: "1 group is a look-alike or less certain. Take a look.", bundle: .module)
        default: return String(localized: "\(checkGroupCount.formatted()) groups are look-alikes or less certain. Look at each one.", bundle: .module)
        }
    }

    var doneText: String? {
        guard safeGroupCount == 0, checkGroupCount == 0, reviewedGroupCount > 0 else { return nil }
        return String(localized: "Every group has been reviewed.", bundle: .module)
    }

    /// One line for the stacked (narrow) layout, where a two-row bar with
    /// buttons would take the height the photo preview needs.
    var compactText: String? {
        if namesLanes { return laneCompactText }
        var parts: [String] = []
        if safeGroupCount == 1 {
            parts.append(String(localized: "1 safe match", bundle: .module))
        } else if safeGroupCount > 1 {
            parts.append(String(localized: "\(safeGroupCount.formatted()) safe matches", bundle: .module))
        }
        if checkGroupCount == 1 {
            parts.append(String(localized: "1 group to check", bundle: .module))
        } else if checkGroupCount > 1 {
            parts.append(String(localized: "\(checkGroupCount.formatted()) groups to check", bundle: .module))
        }
        // No trailing full stop: the counts above have none either.
        if parts.isEmpty {
            return doneText == nil ? nil : String(localized: "Every group has been reviewed", bundle: .module)
        }
        return parts.joined(separator: " · ")
    }

    /// `{n} identical · {m} nearly identical · {k} to check`, parts with 0 omitted.
    private var laneCompactText: String? {
        var parts: [String] = []
        if identicalGroupCount > 0 {
            parts.append(String(localized: "\(identicalGroupCount.formatted()) identical", bundle: .module))
        }
        if nearlyIdenticalGroupCount > 0 {
            parts.append(String(localized: "\(nearlyIdenticalGroupCount.formatted()) nearly identical", bundle: .module))
        }
        if checkGroupCount > 0 {
            parts.append(String(localized: "\(checkGroupCount.formatted()) to check", bundle: .module))
        }
        if parts.isEmpty {
            return doneText == nil ? nil : String(localized: "Every group has been reviewed", bundle: .module)
        }
        return parts.joined(separator: " · ")
    }
}

/// Band above the review body: one row per lane that has groups, and the keep
/// promise under them. The buttons only forward to the caller: "Accept Identical
/// Copies" is the store's `acceptSuggestions(in: .identical)`, and the two
/// "Quick Review" buttons open Quick Review over their lane.
///
/// In the stacked layout the bar is one line of text with no buttons: the
/// commit footer already has Accept Identical and the Options menu has Quick Review.
struct DeduplicateReviewLanesBar: View {
    let lanes: DeduplicateReviewLanes
    /// Files and bytes the identical lane would move, from the store's lane summary.
    var identicalFiles = 0
    var identicalBytes: Int64 = 0
    var isCompact = false
    let onAcceptIdentical: () -> Void
    let onQuickReviewNearlyIdentical: () -> Void
    let onQuickReviewLookAtEach: () -> Void

    var body: some View {
        if isCompact {
            if let text = lanes.compactText {
                VStack(spacing: 0) {
                    Text(verbatim: text)
                        .scaledFont(.label)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, DesignTokens.Spacing.md)
                        // A minimum, not a fixed height: the label grows with
                        // Dynamic Type and the row grows with it. The divider
                        // below takes the last point.
                        .frame(
                            maxWidth: .infinity,
                            minHeight: DesignTokens.DeduplicateLayout.compactLanesBarMinHeight - 1,
                            alignment: .leading
                        )
                    Divider()
                }
                .background(DesignTokens.ColorSystem.panel)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(AccessibilityIdentifiers.dedupeLanes)
            }
        } else if lanes.safeGroupCount > 0 || lanes.checkGroupCount > 0 || lanes.doneText != nil {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                    identicalLane
                    nearlyIdenticalLane
                    checkLane
                    doneLane
                    promiseLine
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            .background(DesignTokens.ColorSystem.panel)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityIdentifiers.dedupeLanes)
        }
    }

    @ViewBuilder
    private var identicalLane: some View {
        if let text = lanes.identicalText(files: identicalFiles, bytes: identicalBytes) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                Text(verbatim: text)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Accept Identical Copies") {
                    onAcceptIdentical()
                }
                .buttonStyle(.borderedMicroDelight)
                .fixedSize()
                .accessibilityIdentifier(AccessibilityIdentifiers.dedupeLanesAcceptSafe)
            }
        }
    }

    @ViewBuilder
    private var nearlyIdenticalLane: some View {
        if let text = lanes.nearlyIdenticalText {
            HStack(spacing: DesignTokens.Spacing.sm) {
                Text(verbatim: text)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Quick Review") {
                    onQuickReviewNearlyIdentical()
                }
                .buttonStyle(.borderedMicroDelight)
                .fixedSize()
                .accessibilityIdentifier(AccessibilityIdentifiers.dedupeLanesQuickReviewNearlyIdentical)
            }
        }
    }

    @ViewBuilder
    private var checkLane: some View {
        if let text = lanes.checkText {
            HStack(spacing: DesignTokens.Spacing.sm) {
                Text(verbatim: text)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Quick Review") {
                    onQuickReviewLookAtEach()
                }
                .buttonStyle(.borderedMicroDelight)
                .fixedSize()
                .accessibilityIdentifier(AccessibilityIdentifiers.dedupeLanesQuickReview)
            }
        }
    }

    @ViewBuilder
    private var doneLane: some View {
        if let text = lanes.doneText {
            Text(verbatim: text)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
        }
    }

    @ViewBuilder
    private var promiseLine: some View {
        if lanes.safeGroupCount > 0 || lanes.checkGroupCount > 0 {
            Text(LocalizedStringKey(DeduplicateReviewLanes.promiseLine), bundle: .module)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Copy and small decisions for the commit footer and Quick Review, kept out of
/// the views so they can be tested (FRX C-13).
enum DeduplicateFooterCopy {
    static let acceptIdenticalHelp = "Keeps one file in every group of identical copies and marks the rest for the Trash"

    static func acceptIdenticalMenuTitle(groupCount: Int) -> String {
        String(localized: "Accept Identical Copies (\(groupCount.formatted()))", bundle: .module)
    }

    /// The lane the Options menu's Quick Review opens. The menu is the only way
    /// in when the lanes bar is compact and shows no buttons, so it must reach
    /// both lanes: nearly identical first while that lane has groups waiting
    /// (it is the quick one), then the groups to look at one by one.
    static func menuQuickReviewLane(nearlyIdenticalGroups: Int) -> DeduplicateReviewLane {
        nearlyIdenticalGroups > 0 ? .nearlyIdentical : .lookAtEach
    }

    /// The single place the footer, the lanes bar and the Options menu accept identical copies.
    @MainActor
    static func acceptIdenticalCopies(in store: DeduplicateSessionStore) {
        store.acceptSuggestions(in: .identical)
    }

    /// Reviewed groups whose every file is marked Delete are skipped by the planner.
    static func fullyMarkedNotice(groupCount: Int) -> String? {
        switch groupCount {
        case ..<1:
            return nil
        case 1:
            return String(localized: "1 group has every photo marked Delete. Chronoframe skips a group when nothing in it is kept. Mark one Keep in it to include it.", bundle: .module)
        default:
            return String(localized: "\(groupCount.formatted()) groups have every photo marked Delete. Chronoframe skips a group when nothing in it is kept. Mark one Keep in each to include them.", bundle: .module)
        }
    }

    /// The notice as a suffix of a confirmation dialog's message.
    static func dialogMessage(_ message: String, fullyMarkedGroupCount: Int) -> String {
        guard let notice = fullyMarkedNotice(groupCount: fullyMarkedGroupCount) else { return message }
        return message + " " + notice
    }

    /// Whether the footer says the free allowance is short of the reviewed plan.
    /// `remaining` is nil when the allowance does not apply or is not known.
    static func showsFreeRemoval(remaining: Int?, reviewedCount: Int) -> Bool {
        guard let remaining else { return false }
        return reviewedCount > remaining
    }

    static func freeRemovalLine(remaining: Int, reviewedCount: Int) -> String {
        if remaining <= 0 {
            return String(localized: "Your free removals are used up.", bundle: .module)
        }
        let removable = remaining == 1
            ? String(localized: "1 duplicate", bundle: .module)
            : String(localized: "\(remaining.formatted()) duplicates", bundle: .module)
        return String(localized: "You can remove \(removable) free. Your reviewed groups hold \(reviewedCount.formatted()).", bundle: .module)
    }

    static func freeBatchCommitTitle(fileCount: Int) -> String {
        fileCount == 1
            ? String(localized: "Move 1 File to Trash Free", bundle: .module)
            : String(localized: "Move \(fileCount.formatted()) Files to Trash Free", bundle: .module)
    }

    /// What the footer status line counts. Beside "Move N Files to Trash Free" it counts
    /// that batch, so the status and the button agree; the free line above them says
    /// how many more the reviewed groups hold.
    static func statusCounts(reviewedFileCount: Int, reviewedBytes: Int64, freeBatch: FreeDedupeBatch?) -> (files: Int, bytes: Int64) {
        guard let freeBatch else { return (reviewedFileCount, reviewedBytes) }
        return (freeBatch.plan.count, freeBatch.plan.totalBytes)
    }

    /// The footer's Accept Identical Copies has nothing to do when no identical group is waiting.
    @MainActor
    static func hasIdenticalCopiesToAccept(in store: DeduplicateSessionStore) -> Bool {
        (store.laneSummaries[.identical]?.groups ?? 0) > 0
    }

    /// One duplicate has no "all": "Unlock to Remove 1 Duplicate", like the unlock
    /// sheet's "Remove all 1 duplicate" branch.
    static func unlockAllTitle(count: Int, bundle: Bundle = .module) -> String {
        count == 1
            ? String(localized: "Unlock to Remove 1 Duplicate", bundle: bundle)
            : String(localized: "Unlock to Remove All \(count.formatted())", bundle: bundle)
    }

    /// Added to the summary after a free removal: what is still waiting.
    static func waitingLine(deferredFileCount: Int) -> String {
        if deferredFileCount == 1 {
            return String(localized: "1 more is waiting. Your choices are saved; scan again to continue.", bundle: .module)
        }
        return String(localized: "\(deferredFileCount.formatted()) more are waiting. Your choices are saved; scan again to continue.", bundle: .module)
    }

    /// The count both confirmation dialogs show: the frozen plan when one is
    /// prepared (a free batch), otherwise what the reviewed groups would move.
    @MainActor
    static func confirmationFileCount(for store: DeduplicateSessionStore) -> Int {
        store.preparedCommitCount ?? store.reviewedDeletionPlan().count
    }
}
