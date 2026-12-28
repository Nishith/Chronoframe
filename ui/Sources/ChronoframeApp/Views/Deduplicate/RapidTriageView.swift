#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import SwiftUI

/// Which groups Quick Review walks through, and when it offers to accept the rest.
/// Pure, so the rules are tested without a view (FRX C-13).
enum QuickReviewScope {
    /// The unreviewed groups of one lane, in review order.
    static func clusters(
        in lane: DeduplicateReviewLane,
        from clusters: [DuplicateCluster],
        reviewedIDs: Set<DuplicateCluster.ID>,
        laneOf: (DuplicateCluster) -> DeduplicateReviewLane
    ) -> [DuplicateCluster] {
        clusters.filter { !reviewedIDs.contains($0.id) && laneOf($0) == lane }
    }

    /// What "Accept the Rest" accepts: the groups from the person's position on that are
    /// still unreviewed. A group they skipped earlier is behind that position and stays whole.
    static func restClusters(
        from walk: [DuplicateCluster],
        currentIndex: Int,
        reviewedIDs: Set<DuplicateCluster.ID>
    ) -> [DuplicateCluster] {
        guard currentIndex < walk.count else { return [] }
        return walk[max(currentIndex, 0)...].filter { !reviewedIDs.contains($0.id) }
    }

    /// The number on "Accept the Rest": only for nearly identical groups, only once
    /// the person has passed at least one group, and only while groups remain.
    static func acceptTheRestCount(lane: DeduplicateReviewLane, currentIndex: Int, remainingInLane: Int) -> Int? {
        guard lane == .nearlyIdentical, currentIndex >= 1, remainingInLane > 0 else { return nil }
        return remainingInLane
    }

    static func acceptTheRestTitle(remaining: Int) -> String {
        String(localized: "Accept the Rest (\(remaining.formatted()))", bundle: .module)
    }

    /// The header's "reclaimable" figure: the accepted groups only, from the same
    /// plan as the review footer (#107).
    @MainActor
    static func reclaimableBytes(in store: DeduplicateSessionStore) -> Int64 {
        store.reviewedDeletionPlan().totalBytes
    }

    /// The header's figure in words; nil when there is nothing to reclaim, as in the footer.
    static func reclaimableText(bytes: Int64) -> String? {
        guard bytes > 0 else { return nil }
        return String(localized: "\(DeduplicateByteCount.string(bytes)) reclaimable", bundle: .module)
    }

    struct ComparisonPair: Identifiable, Equatable, Sendable {
        let leftPath: String
        let rightPath: String

        var id: String { "\(leftPath)\0\(rightPath)" }
    }

    /// Clamps Skip/Accept advancement so pressing Left Arrow on the completion
    /// screen never increments past `totalCount` (CF-46).
    static func nextIndexAfterAdvance(currentIndex: Int, totalCount: Int) -> Int {
        guard totalCount > 0 else { return 0 }
        let clamped = max(0, min(currentIndex, totalCount))
        return min(clamped + 1, totalCount)
    }

    /// Bounded progress in `[0, 1]` so `ProgressView` never receives `> 1.0` (CF-46).
    static func progress(currentIndex: Int, totalCount: Int) -> Double {
        guard totalCount > 0 else { return 1.0 }
        return min(1.0, max(0.0, Double(currentIndex) / Double(totalCount)))
    }

    /// Resolves the keeper + compare image pair for the comparison sheet, or `nil`
    /// on the completion screen or for clusters with fewer than two distinct members
    /// so Space/Compare never presents an empty unclosable sheet (CF-46).
    static func comparisonPair(
        for cluster: DuplicateCluster?,
        isSuggestedKeeper: (PhotoCandidate, DuplicateCluster) -> Bool
    ) -> ComparisonPair? {
        guard let cluster, cluster.members.count >= 2 else { return nil }
        let keeper = cluster.members.first { isSuggestedKeeper($0, cluster) }
            ?? cluster.members.first
        guard let keeper,
              let other = cluster.members.first(where: { $0.id != keeper.id }) else {
            return nil
        }
        return ComparisonPair(leftPath: keeper.path, rightPath: other.path)
    }
}

struct RapidTriageView: View {
    @ObservedObject var sessionStore: DeduplicateSessionStore
    @ObservedObject var thumbnailLoader: DedupeThumbnailLoader
    @State private var currentIndex: Int = 0
    @State private var comparisonPair: QuickReviewScope.ComparisonPair?
    @State private var dragOffset: CGSize = .zero
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let lane: DeduplicateReviewLane
    /// The groups to walk through, fixed when Quick Review opens: accepting a
    /// group takes it out of the store's unreviewed set, and the list under the
    /// person's position must not shift.
    @State private var clustersToReview: [DuplicateCluster]

    init(
        sessionStore: DeduplicateSessionStore,
        thumbnailLoader: DedupeThumbnailLoader,
        lane: DeduplicateReviewLane,
        clustersToReview: [DuplicateCluster]
    ) {
        self.sessionStore = sessionStore
        self.thumbnailLoader = thumbnailLoader
        self.lane = lane
        self._clustersToReview = State(initialValue: clustersToReview)
    }

    private var currentCluster: DuplicateCluster? {
        guard currentIndex < clustersToReview.count else { return nil }
        return clustersToReview[currentIndex]
    }

    private var progress: Double {
        QuickReviewScope.progress(currentIndex: currentIndex, totalCount: clustersToReview.count)
    }

    private var currentComparisonPair: QuickReviewScope.ComparisonPair? {
        QuickReviewScope.comparisonPair(for: currentCluster) { member, cluster in
            sessionStore.isSuggestedKeeper(member, in: cluster)
        }
    }

    private var reclaimableBytes: Int64 {
        QuickReviewScope.reclaimableBytes(in: sessionStore)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if let cluster = currentCluster {
                clusterCard(cluster)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                completionView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()
            actionBar
        }
        .background(DesignTokens.ColorSystem.panel)
        .frame(minWidth: 700, minHeight: 550)
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 6) {
            HStack {
                Text("Quick Review")
                    .font(.headline)
                Spacer()
                Text("\(currentIndex) of \(clustersToReview.count) reviewed")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.ColorSystem.metadataText)
                if let reclaimable = QuickReviewScope.reclaimableText(bytes: reclaimableBytes) {
                    Circle()
                        .fill(DesignTokens.ColorSystem.separatorText)
                        .frame(width: 3, height: 3)
                        .accessibilityHidden(true)
                    Text(verbatim: reclaimable)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.ColorSystem.metadataText)
                }
                Button("Exit") { dismiss() }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            ProgressView(value: progress)
                .tint(DesignTokens.ColorSystem.accentAction)
                .accessibilityLabel("Quick Review progress")
                .accessibilityValue(PluralPhrases.triageProgress(current: currentIndex, total: clustersToReview.count))
        }
        .padding(DesignTokens.Spacing.md)
    }

    // MARK: - Cluster Card

    private func clusterCard(_ cluster: DuplicateCluster) -> some View {
        VStack(spacing: DesignTokens.Spacing.md) {
            if let annotation = cluster.annotation, !annotation.warnings.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                    Text("Review carefully — \(MatchReasonFormatter.warningSummary(annotation.warnings[0]))")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.1))
                .clipShape(Capsule())
            }

            heroImage(for: cluster)
                .offset(dragOffset)
                .gesture(swipeGesture)
                .motion(.spring(response: 0.3), value: dragOffset)
                .accessibilityLabel("Suggested keeper for this duplicate group")
                .accessibilityHint("Swipe right or press Return to accept; swipe left or press the Left arrow to skip.")

            memberStrip(for: cluster)

            if let annotation = cluster.annotation {
                Text(MatchReasonFormatter.oneLiner(annotation))
                    .font(.caption)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            }
        }
        .padding(DesignTokens.Spacing.lg)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(DeduplicateAccessibilityText.rapidTriageLabel(
            cluster: cluster,
            currentIndex: currentIndex,
            totalCount: clustersToReview.count
        ))
        .accessibilityValue(DeduplicateAccessibilityText.rapidTriageValue(
            cluster: cluster,
            reclaimableBytes: reclaimableBytes
        ))
        .accessibilityAction(named: "Accept") {
            acceptCurrent()
        }
        .accessibilityAction(named: "Skip") {
            skipCurrent()
        }
        .accessibilityAction(named: "Compare") {
            openComparison()
        }
    }

    private func heroImage(for cluster: DuplicateCluster) -> some View {
        let keeper = cluster.members.first { sessionStore.isSuggestedKeeper($0, in: cluster) }
            ?? cluster.members.first
        return Group {
            if let keeper {
                DedupeThumbnailView(
                    path: keeper.path,
                    size: CGSize(width: 400, height: 300),
                    loader: thumbnailLoader
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(radius: 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Suggested keeper")
                .accessibilityValue(URL(fileURLWithPath: keeper.path).lastPathComponent)
                .accessibilityAddTraits(.isImage)
            }
        }
    }

    private func memberStrip(for cluster: DuplicateCluster) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(cluster.members) { member in
                    let isKeeper = sessionStore.isSuggestedKeeper(member, in: cluster)
                    let isProtected = sessionStore.isKeptByProtection(path: member.path)
                    // What Accept will store (a protected edited variant is kept).
                    let isKept = sessionStore.suggestedDecision(for: member, in: cluster) == .keep
                    let glyph: DedupeDecisionGlyph = isProtected ? .protected : (isKept ? .keep : .delete)
                    // Triage shows the cluster's *suggestion* — nothing is
                    // committed until the user accepts/skips — so the label is
                    // phrased as a suggestion, not a final keep/delete decision.
                    let suggestionLabel = isKept ? "Suggested keeper" : "Suggested for removal"
                    DedupeThumbnailView(
                        path: member.path,
                        size: CGSize(width: 56, height: 56),
                        loader: thumbnailLoader
                    )
                    .opacity(isKept ? 1.0 : 0.6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .stroke(isKept ? DesignTokens.ColorSystem.statusSuccess : Color.clear, lineWidth: 2)
                    )
                    // Non-color cue: a glyph badge so the suggested keeper is
                    // distinguishable without relying on the green stroke.
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: glyph.symbolName)
                            .font(.system(size: 14))
                            .foregroundStyle(
                                isKept ? DesignTokens.ColorSystem.statusSuccess : DesignTokens.ColorSystem.inkMuted,
                                Color.white
                            )
                            .padding(2)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(DeduplicateAccessibilityText.memberLabel(
                        member: member,
                        isSuggestedKeeper: isKeeper,
                        keeperReason: cluster.annotation?.keeperReason,
                        protectedFolderName: isProtected
                            ? DeduplicateAccessibilityText.protectedFolderName(
                                matchedFolder: sessionStore.protectedFolder(containing: member.path)
                            )
                            : nil
                    ))
                    .accessibilityValue(suggestionLabel)
                    .accessibilityAddTraits(.isImage)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(DeduplicateAccessibilityText.membersInGroupLabel(cluster))
    }

    // MARK: - Action Bar

    private var actionBar: some View {
        HStack(spacing: DesignTokens.Spacing.lg) {
            Button {
                skipCurrent()
            } label: {
                Label("Skip", systemImage: "arrow.right")
            }
            .disabled(currentCluster == nil)
            .keyboardShortcut(.leftArrow, modifiers: [])

            Button {
                openComparison()
            } label: {
                Label("Compare", systemImage: "rectangle.on.rectangle")
            }
            .disabled(currentComparisonPair == nil)
            .keyboardShortcut(.space, modifiers: [])
            .sheet(item: $comparisonPair) { pair in
                ComparisonOverlayView(leftPath: pair.leftPath, rightPath: pair.rightPath)
                    .frame(minWidth: 600)
            }

            Button {
                acceptCurrent()
            } label: {
                Label("Accept", systemImage: "checkmark.circle")
            }
            .buttonStyle(.borderedProminent)
            .disabled(currentCluster == nil)
            .keyboardShortcut(.return, modifiers: [])

            if currentCluster != nil, let remaining = acceptTheRestCount {
                Button(QuickReviewScope.acceptTheRestTitle(remaining: remaining)) {
                    acceptTheRest()
                }
                .accessibilityIdentifier(AccessibilityIdentifiers.quickReviewAcceptRest)
            }

            // Stacked `.keyboardShortcut` modifiers on a single Button
            // collapse to the last one wins, so the right-arrow binding
            // used to be silently dropped. Use an invisible second
            // button to register the second shortcut.
            Button(action: acceptCurrent) {
                EmptyView()
            }
            .disabled(currentCluster == nil)
            .keyboardShortcut(.rightArrow, modifiers: [])
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
        .padding(DesignTokens.Spacing.md)
    }

    // MARK: - Completion

    private var completionView: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(DesignTokens.ColorSystem.statusSuccess)
            Text("All groups reviewed")
                .font(.title3.weight(.semibold))
            Text("Return to the main review to commit your decisions.")
                .font(.caption)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - Actions

    private func acceptCurrent() {
        guard let cluster = currentCluster else { return }
        sessionStore.acceptSuggestionsForCluster(cluster)
        advance()
    }

    /// The groups from the person's position on that are still unreviewed: exactly what
    /// "Accept the Rest" accepts. Groups they skipped earlier are not among them.
    private var restClusters: [DuplicateCluster] {
        QuickReviewScope.restClusters(
            from: clustersToReview,
            currentIndex: currentIndex,
            reviewedIDs: sessionStore.approvedClusterIDs
        )
    }

    private var acceptTheRestCount: Int? {
        QuickReviewScope.acceptTheRestCount(
            lane: lane,
            currentIndex: currentIndex,
            remainingInLane: restClusters.count
        )
    }

    /// Accepts the suggestion for every group from here on that is still unreviewed,
    /// then shows the completion screen. Skipped groups stay unreviewed. Nothing is
    /// moved to the Trash here.
    private func acceptTheRest() {
        sessionStore.acceptSuggestions(forClusters: restClusters)
        dragOffset = .zero
        currentIndex = clustersToReview.count
    }

    private func openComparison() {
        guard let pair = currentComparisonPair else { return }
        comparisonPair = pair
    }

    private func skipCurrent() {
        guard currentCluster != nil else { return }
        advance()
    }

    private func advance() {
        guard currentIndex < clustersToReview.count else { return }
        Motion.withMotion(.easeInOut(duration: 0.2), reduceMotion: reduceMotion) {
            dragOffset = .zero
            currentIndex = QuickReviewScope.nextIndexAfterAdvance(
                currentIndex: currentIndex,
                totalCount: clustersToReview.count
            )
        }
    }

    private var swipeGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                dragOffset = value.translation
            }
            .onEnded { value in
                switch RapidTriageSwipe.outcome(forTranslationWidth: value.translation.width) {
                case .accept: acceptCurrent()
                case .skip: skipCurrent()
                case .none: break
                }
                dragOffset = .zero
            }
    }

}
