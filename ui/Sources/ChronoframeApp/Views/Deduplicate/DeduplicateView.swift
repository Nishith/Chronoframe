#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import SwiftUI
import QuickLook
import TipKit

/// Top-level workspace for the Deduplicate sidebar destination. Branches
/// between idle / scanning / reviewing / committing / completed states and
/// hosts the cluster review split-pane.
struct DeduplicateView: View {
    @ObservedObject var appState: AppState
    @ObservedObject private var sessionStore: DeduplicateSessionStore
    @ObservedObject private var preferencesStore: PreferencesStore
    /// Read for the free removal footer; the footer must redraw when the allowance resolves.
    @ObservedObject private var trialStatusStore: TrialStatusStore
    @StateObject private var thumbnailLoader = DedupeThumbnailLoader()
    @Environment(\.undoManager) private var undoManager
    @State private var showingComparisonInspector = false

    @State private var focusedClusterID: UUID?
    @AccessibilityFocusState private var accessibilityFocusedClusterID: UUID?
    @State private var focusedMemberPath: String?
    @State private var confidenceFilter: DedupeClusterConfidenceFilter = .all
    @State private var showingCommitConfirmation = false
    @State private var showingCommitReviewedConfirmation = false
    /// The open Quick Review; set by whichever control opened it. The sheet is given this
    /// value: read back from separate state, it could still be the lane from before the press.
    @State private var quickReview: QuickReviewRequest?
    @AppStorage("didOnboardDeduplicate") private var didOnboardDeduplicate = false
    @State private var selectedDedupeItemURL: URL? = nil
    /// `savedAt` of the restored review whose banner the user dismissed. The store
    /// owns `restoredReview` (read-only here), so dismissal is local to the view.
    @State private var dismissedRestoredReviewSavedAt: Date?
    /// True once the saved focus has been applied for the current restore.
    @State private var hasAppliedRestoredFocus = false

    init(appState: AppState) {
        self.appState = appState
        self._sessionStore = ObservedObject(wrappedValue: appState.deduplicateSessionStore)
        self._preferencesStore = ObservedObject(wrappedValue: appState.preferencesStore)
        self._trialStatusStore = ObservedObject(wrappedValue: appState.trialStatusStore)
    }

    var body: some View {
        Group {
            switch sessionStore.status {
            case .idle:
                idleView
            case .scanning:
                scanningView
            case .committing:
                committingView
            case .readyToReview:
                if sessionStore.clusters.isEmpty {
                    emptyResultsView
                } else {
                    reviewView
                }
            case .completed:
                completedView
            case .reverting:
                revertingView
            case .reverted:
                revertedView
            case .failed(let message):
                failureView(message: message)
            }
        }
        .safeAreaInset(edge: .bottom) {
            // The review screen reserves its own inset: its `.inspector` lays
            // the review out to the window's bottom edge regardless of an inset
            // from out here, which drew the counter over the commit buttons.
            if !isShowingReview {
                trialIndicator
            }
        }
        .modifier(DeduplicateNavigationTitle(title: navigationTitle))
        .task {
            // Lives here rather than in the indicator: the indicator renders
            // nothing until the status resolves, so it has no view to attach a
            // task to at the moment the first read is needed.
            await appState.refreshTrialStatusIfMetered()
        }
        .onChange(of: sessionStore.commitSummary) { _, _ in
            // A commit moves the ledger, not the entitlement, so nothing else
            // would prompt a re-read.
            Task { await appState.refreshTrialStatusIfMetered() }
        }
        .onDisappear { thumbnailLoader.purgeCache() }
        .onChange(of: sessionStore.status) { _, newValue in
            if newValue == .completed || newValue == .reverted {
                #if canImport(AppKit)
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                #endif
            }
        }
        .onChange(of: sessionStore.restoredReview) { _, newValue in
            hasAppliedRestoredFocus = false
            if newValue == nil {
                dismissedRestoredReviewSavedAt = nil
            }
        }
        .onChange(of: appState.deduplicateDestinationPath) { _, _ in
            refreshSavedReview()
            appState.refreshDeduplicateFolderRules()
        }
        .onAppear {
            sessionStore.undoManager = undoManager
            refreshSavedReview()
            appState.refreshDeduplicateFolderRules()
        }
        .onChange(of: undoManager) { _, newUndoManager in
            sessionStore.undoManager = newUndoManager
        }
    }

    // MARK: - Idle

    private var isShowingReview: Bool {
        if case .readyToReview = sessionStore.status, !sessionStore.clusters.isEmpty {
            return true
        }
        return false
    }

    private var navigationTitle: String {
        DeduplicateNavigationTitle.title(
            isShowingReview: isShowingReview,
            emptyTitleFallsBackToAppName: DesignTokens.Sidebar.systemPlacesSidebarBelowToolbar
        )
    }

    /// How much of the duplicate allowance is left (T16). The padding is inside
    /// the label's conditional so an unlocked customer gets no inset at all
    /// rather than an empty band of it.
    private var trialIndicator: some View {
        TrialIndicatorLabel(
            appState: appState,
            meter: .dedupe,
            // 8 pt in total: every point here comes off the compact preview.
            insets: EdgeInsets(
                top: 4,
                leading: DesignTokens.Layout.sectionSpacing,
                bottom: 4,
                trailing: DesignTokens.Layout.sectionSpacing
            ),
            fillsWidth: true
        )
    }

    private var destinationCard: some View {
        MeridianSurfaceCard(
            style: .inner,
            tint: appState.deduplicateDestinationPath.isEmpty ? DesignTokens.ColorSystem.statusDanger : DesignTokens.ColorSystem.statusSuccess
        ) {
            ViewThatFits(in: .horizontal) {
                DeduplicateDestinationCardContent(appState: appState, preferencesStore: preferencesStore, setupStore: appState.setupStore, historyStore: appState.historyStore, isVertical: false)
                DeduplicateDestinationCardContent(appState: appState, preferencesStore: preferencesStore, setupStore: appState.setupStore, historyStore: appState.historyStore, isVertical: true)
            }
        }
    }

    private var idleView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Layout.sectionSpacing) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Deduplicate")
                        .scaledFont(.title)
                    Text("Find and remove duplicate photos and videos. Removed files go to the Trash.")
                        .scaledFont(.subtitle)
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                    Text("Organize already sets aside exact copies it meets while copying. Deduplicate checks the whole library, including look-alikes.")
                        .scaledFont(.label)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Deduplicate. Find and remove duplicate photos and videos. Removed files go to the Trash. Organize already sets aside exact copies it meets while copying. Deduplicate checks the whole library, including look-alikes.")

                if !didOnboardDeduplicate {
                    OnboardingCard(
                        icon: "square.stack.3d.up",
                        title: "How Deduplicate works",
                        subtitle: "Three steps before anything moves.",
                        bullets: [
                            "We group similar photos and duplicate videos.",
                            "We pick one likely keeper using sharpness, faces, file size, and resolution.",
                            "You approve; others go to the Trash and can be restored from History."
                        ],
                        accessibilitySummary: "How Deduplicate works. We group similar photos and duplicate videos, suggest a keeper, and you approve.",
                        onDismiss: { didOnboardDeduplicate = true }
                    )
                }

                destinationCard

                if !appState.deduplicateDestinationPath.isEmpty {
                    ProtectedFoldersCard(appState: appState, sessionStore: sessionStore)
                }

                pausedReviewSection

                savedReviewSection

                deduplicateRunHistorySection

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Detection")
                        .font(.headline)
                    Picker("Similarity preset", selection: $preferencesStore.dedupeSimilarityPreset) {
                        ForEach(DedupeSimilarityPreset.allCases) { preset in
                            Text(LocalizedStringKey(preset.title), bundle: .module).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(LocalizedStringKey(preferencesStore.dedupeSimilarityPreset.subtitle), bundle: .module)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    // Engine tuning (burst window, etc.) lives in Settings →
                    // Deduplicate; the preset is the only pre-scan decision a
                    // user should have to make here.
                }

            }
            .padding(DesignTokens.Layout.contentPadding)
            .frame(maxWidth: DesignTokens.Layout.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        // Pinned: a few recent folders and cards put it below the fold, and the
        // screen then showed no way to start.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            startScanBar
        }
    }

    private var startScanBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Spacer()
                Button {
                    startScan()
                } label: {
                    Label("Start Scan", systemImage: "magnifyingglass")
                        .padding(.horizontal, 4)
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(appState.deduplicateDestinationPath.isEmpty)
                .popoverTip(DeduplicateWorkspaceTip(), arrowEdge: .top)
                .layoutProbe(.deduplicateStartScan)
            }
            .padding(.horizontal, DesignTokens.Layout.contentPadding)
            .padding(.vertical, DesignTokens.Spacing.sm)
            .frame(maxWidth: DesignTokens.Layout.contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .background(DesignTokens.ColorSystem.panel)
    }

    @ViewBuilder
    private var deduplicateRunHistorySection: some View {
        if !sessionStore.runHistory.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Recent Deduplicate Folders")
                        .font(.headline)
                    Spacer()
                }

                VStack(spacing: 8) {
                    ForEach(sessionStore.runHistory.prefix(5)) { record in
                        DeduplicateRunHistoryRow(record: record) {
                            appState.useDeduplicateHistoryFolder(record)
                        }
                    }
                }
            }
            .accessibilityIdentifier(AccessibilityIdentifiers.dedupeFolderHistorySection)
        }
    }

    @ViewBuilder
    private var pausedReviewSection: some View {
        if sessionStore.hasPausedReview {
            let canResume = canResumePausedReview
            PausedDeduplicateReviewCard(
                shownMetrics: Self.pausedReviewMetrics(for: sessionStore),
                settingsChanged: !canResume,
                resume: resumePausedReview,
                discard: resetDeduplicate
            )
            .accessibilityIdentifier(AccessibilityIdentifiers.dedupePausedScanSection)
        }
    }

    @ViewBuilder
    private var savedReviewSection: some View {
        if let snapshot = sessionStore.savedReviewForCurrentFolder,
           !sessionStore.hasPausedReview,
           !appState.deduplicateDestinationPath.isEmpty {
            DeduplicateSavedReviewCard(
                snapshot: snapshot,
                resume: startScan,
                discard: discardSavedReview
            )
        }
    }

    // MARK: - Scanning

    private var scanningView: some View {
        DeduplicateStatusView(
            style: .progress,
            title: sessionStore.currentPhase.map { AppLocalization.string($0.title) }
                ?? String(localized: "Scanning", bundle: .module),
            message: sessionStore.clusters.isEmpty
                ? nil
                : PluralPhrases.groupsFoundSoFar(sessionStore.clusters.count),
            detail: Self.progressDetail(completed: sessionStore.phaseCompleted, total: sessionStore.phaseTotal),
            primary: {
                Button("Cancel", role: .destructive) {
                    appState.cancelRun()
                }
                .buttonStyle(.borderedMicroDelight)
            }
        )
    }

    // MARK: - Committing

    /// In-flight commit (moving selected files to Trash). Mirrors the
    /// scanning/reverting status surfaces so the user gets live progress
    /// instead of the frozen review UI. `consumeCommit` drives
    /// `phaseCompleted`/`phaseTotal` off the executor's per-item events.
    /// Cancelling is safe: `DeduplicateExecutor.commit` honours the cancel
    /// flag and finalises a PENDING->ABORTED receipt for everything already
    /// trashed, which stays revertable from Run History.
    private var committingView: some View {
        let total = sessionStore.phaseTotal
        return DeduplicateStatusView(
            style: .progress,
            title: Self.committingTitle(fileCount: total),
            detail: Self.progressDetail(completed: sessionStore.phaseCompleted, total: total),
            primary: {
                Button("Cancel", role: .destructive) {
                    appState.cancelRun()
                }
                .buttonStyle(.borderedMicroDelight)
                .accessibilityIdentifier(AccessibilityIdentifiers.dedupeCancelCommitButton)
            }
        )
    }

    // MARK: - Empty

    private var emptyResultsView: some View {
        DeduplicateStatusView(
            style: .success,
            title: String(localized: "Nothing to deduplicate", bundle: .module),
            message: sessionStore.summary.map(Self.emptyResultsMessage),
            primary: {
                Button("Scan Again") {
                    startScan()
                }
                .buttonStyle(.prominentMicroDelight)
            },
            secondary: {
                Button("Change Folder") {
                    resetDeduplicate()
                }
                .buttonStyle(.borderedMicroDelight)
                .accessibilityIdentifier(AccessibilityIdentifiers.dedupeChangeFolderButton)
            }
        )
    }

    // MARK: - Review

    private var reviewView: some View {
        GeometryReader { geometry in
            let lanes = DeduplicateReviewLanes(
                clusters: sessionStore.clusters,
                reviewedIDs: Set(sessionStore.reviewedClusters.map(\.id)),
                lane: sessionStore.lane(for:)
            )
            VStack(spacing: 0) {
                restoredReviewBanner
                DeduplicateReviewLanesBar(
                    lanes: lanes,
                    identicalFiles: sessionStore.laneSummaries[.identical]?.files ?? 0,
                    identicalBytes: sessionStore.laneSummaries[.identical]?.bytes ?? 0,
                    isCompact: DeduplicateReviewLayout.mode(forWidth: geometry.size.width) == .compact,
                    onAcceptIdentical: { DeduplicateFooterCopy.acceptIdenticalCopies(in: sessionStore) },
                    onQuickReviewNearlyIdentical: { openQuickReview(.nearlyIdentical) },
                    onQuickReviewLookAtEach: { openQuickReview(.lookAtEach) }
                )
                reviewBody(for: geometry.size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                commitFooter
            }
            .quickLookPreview($selectedDedupeItemURL)
            .background {
                Group {
                    Button { navigateCluster(by: -1) } label: { EmptyView() }
                        .keyboardShortcut(.upArrow, modifiers: [])
                    Button { navigateCluster(by: 1) } label: { EmptyView() }
                        .keyboardShortcut(.downArrow, modifiers: [])
                }
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            }
        }
        .onAppear {
            applyRestoredFocus()
            alignFocusWithVisibleClusters()
        }
        .onChange(of: sessionStore.clusters.map(\.id)) { alignFocusWithVisibleClusters() }
        .onChange(of: confidenceFilter) { alignFocusWithVisibleClusters() }
        .onChange(of: focusedClusterID) { _, newID in
            // Plain write: it records where the user is without marking the review changed.
            if sessionStore.reviewFocusClusterID != newID {
                sessionStore.reviewFocusClusterID = newID
            }
            if accessibilityFocusedClusterID != newID {
                accessibilityFocusedClusterID = newID
            }
        }
        .onChange(of: accessibilityFocusedClusterID) { _, newID in
            let selection = DedupeAccessibilityFocusSelection.selectedClusterID(
                accessibilityFocusedClusterID: newID,
                currentSelection: focusedClusterID
            )
            if focusedClusterID != selection {
                focusedClusterID = selection
            }
        }
        // Inside the inspector, not outside it: `.inspector` ignores a bottom
        // inset applied around it, so the counter would overlap the footer.
        .safeAreaInset(edge: .bottom) {
            trialIndicator
        }
        .inspector(isPresented: $showingComparisonInspector) {
            if let paths = sideBySideComparisonPaths {
                ComparisonOverlayView(
                    leftPath: paths.left,
                    rightPath: paths.right,
                    onDismiss: { showingComparisonInspector = false }
                )
                .inspectorColumnWidth(min: 300, ideal: 400, max: 600)
            } else {
                ContentUnavailableView("Select a group with at least two items to compare", systemImage: "rectangle.on.rectangle")
                    .inspectorColumnWidth(min: 300, ideal: 400, max: 600)
            }
        }
    }

    @ViewBuilder
    private func reviewBody(for availableSize: CGSize) -> some View {
        switch DeduplicateReviewLayout.mode(forWidth: availableSize.width) {
        case .wide:
            HSplitView {
                reviewClusterList
                    .frame(
                        minWidth: DesignTokens.DeduplicateLayout.clusterListMinWidth,
                        idealWidth: DesignTokens.DeduplicateLayout.clusterListIdealWidth,
                        maxWidth: DesignTokens.DeduplicateLayout.clusterListMaxWidth
                    )

                reviewClusterDetail
                    .frame(minWidth: DesignTokens.DeduplicateLayout.detailMinWidth)
            }
            // Left to size itself, the AppKit split view came out ~15pt wider
            // than the window, clipping the detail pane's right edge (the
            // metadata card and Accept & Next).
            .frame(width: availableSize.width)
        case .compact:
            // Sized from the body's own height, so the banner and the lanes bar
            // above it (whatever their height) are already out of the budget.
            GeometryReader { body in
                VStack(spacing: 0) {
                    reviewClusterList
                        .frame(height: DeduplicateReviewLayout.compactClusterListHeight(forBodyHeight: body.size.height))
                    Divider()
                    reviewClusterDetail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .frame(minHeight: DesignTokens.DeduplicateLayout.compactPreviewMinHeight)
                }
            }
            .frame(minHeight: DesignTokens.DeduplicateLayout.compactClusterListMinHeight
                + DesignTokens.DeduplicateLayout.compactPreviewMinHeight)
        }
    }

    private var reviewClusterList: some View {
        ClusterListPane(
            sessionStore: sessionStore,
            clusters: sessionStore.clusters,
            decisions: sessionStore.decisions,
            approvedClusterIDs: sessionStore.approvedClusterIDs,
            // Use the reviewed-only plan: clusters the user hasn't
            // approved yet shouldn't contribute preselected-delete
            // counts to the per-cluster recoverable-bytes column. This
            // matches the AGENTS.md invariant that non-exact / weak
            // matches stay review-only until the user confirms.
            deletionPlan: sessionStore.reviewedDeletionPlan(),
            focusedClusterID: $focusedClusterID,
            focusedMemberPath: $focusedMemberPath,
            thumbnailLoader: thumbnailLoader,
            confidenceFilter: $confidenceFilter,
            videoAnalysisNote: Self.videoAnalysisNote(for: sessionStore.summary),
            onKeepAll: { sessionStore.keepAllInCluster($0) },
            onAcceptSuggestion: { sessionStore.acceptSuggestionsForCluster($0) },
            onDeleteAll: { sessionStore.deleteAllInCluster($0) },
            accessibilityFocusedClusterID: $accessibilityFocusedClusterID
        )
    }

    private var reviewClusterDetail: some View {
        ClusterDetailPane(
            cluster: focusedCluster,
            focusedMemberPath: $focusedMemberPath,
            sessionStore: sessionStore,
            thumbnailLoader: thumbnailLoader,
            showingComparisonOverlay: $showingComparisonInspector,
            onAcceptAndAdvance: advanceToNextCluster,
            onPreview: { path in
                selectedDedupeItemURL = URL(fileURLWithPath: path)
            },
            rootPath: appState.deduplicateDestinationPath,
            onProtectFolder: { appState.addProtectedFolder($0) }
        )
    }

    private var commitFooter: some View {
        let plan = sessionStore.reviewedDeletionPlan()
        let toDelete = plan.count
        let bytes = plan.totalBytes
        let hardDelete = false
        let editedVersionsKept = plan.editedVariantsKeptCount
        let protectedKept = sessionStore.reviewedProtectionKeptCount(reviewedPlan: plan)

        let reviewedCount = sessionStore.reviewedClusters.count
        let unreviewedCount = max(0, sessionStore.clusters.count - reviewedCount)
        let confirmationCount = DeduplicateFooterCopy.confirmationFileCount(for: sessionStore)
        let fullyMarkedCount = sessionStore.fullyMarkedClusterIDs.count
        let freeRemaining = dedupeAllowanceRemaining

        return VStack(alignment: .leading, spacing: 10) {
            // One line at every window height: as cards the three safeguards took
            // about 200pt from the group list and the preview.
            TrustProofSurface(items: TrustProofModel.deduplicateSafetySummary(
                reviewedGroups: reviewedCount,
                unreviewedGroups: unreviewedCount,
                willDeleteCount: toDelete,
                isRemovalPaused: sessionStore.protectionBlock != nil
            ), isCondensed: true)
            .padding(.horizontal, DesignTokens.Spacing.md)

            Divider()
                .foregroundStyle(DesignTokens.ColorSystem.hairline)

            if let freeRemaining, DeduplicateFooterCopy.showsFreeRemoval(remaining: freeRemaining, reviewedCount: toDelete) {
                Text(DeduplicateFooterCopy.freeRemovalLine(remaining: freeRemaining, reviewedCount: toDelete))
                    .font(.callout)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let block = sessionStore.protectionBlock {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    Text(ProtectedFoldersCopy.blockNote(for: block.problems))
                        .font(.callout)
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(AccessibilityIdentifiers.dedupeProtectionBlockNote)
                    // The review is kept; the start screen's card changes the list, then Return to Scan.
                    Button(ProtectedFoldersCopy.showProtectedFolders) {
                        sessionStore.pauseReview()
                    }
                    .buttonStyle(.borderedMicroDelight)
                    .accessibilityIdentifier(AccessibilityIdentifiers.dedupeShowProtectedFoldersButton)
                }
            }

            ViewThatFits(in: .horizontal) {
                commitFooterWide(toDelete: toDelete, bytes: bytes, hardDelete: hardDelete, editedVersionsKept: editedVersionsKept, protectedKept: protectedKept)
                commitFooterMedium(toDelete: toDelete, bytes: bytes, hardDelete: hardDelete, editedVersionsKept: editedVersionsKept, protectedKept: protectedKept)
                commitFooterCompact(toDelete: toDelete, bytes: bytes, hardDelete: hardDelete, editedVersionsKept: editedVersionsKept, protectedKept: protectedKept)
            }
        }
        .layoutProbe(.deduplicateCommitFooter)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifiers.dedupeCommitFooter)
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity)
        .background(DesignTokens.ColorSystem.panel)
        .onChange(of: sessionStore.wantsFreeBatchConfirmation) { _, _ in
            handleFreeBatchConfirmationRequest()
        }
        .onAppear {
            handleFreeBatchConfirmationRequest()
        }
        .confirmationDialog(
            confirmationCount == 1
                ? String(localized: "Move 1 file to Trash?", bundle: .module)
                : String(localized: "Move \(String(confirmationCount.formatted())) files to Trash?", bundle: .module),
            isPresented: $showingCommitConfirmation
        ) {
            Button("Move to Trash", role: .destructive) {
                appState.commitDeduplicateDecisions()
            }
            Button("Cancel", role: .cancel) {
                sessionStore.discardPreparedCommitPlan()
            }
        } message: {
            Text(DeduplicateFooterCopy.dialogMessage(
                Self.trashCommitMessage(
                    byteCount: sessionStore.preparedCommitPlan?.totalBytes ?? bytes,
                    availableCapacity: deduplicateVolumeAvailableCapacity
                ),
                fullyMarkedGroupCount: fullyMarkedCount
            ))
        }
        .confirmationDialog(
            reviewedCommitDialogTitle,
            isPresented: $showingCommitReviewedConfirmation
        ) {
            Button("Move to Trash", role: .destructive) {
                appState.commitDeduplicateDecisions()
            }
            Button("Cancel", role: .cancel) {
                sessionStore.discardPreparedCommitPlan()
            }
        } message: {
            Text(DeduplicateFooterCopy.dialogMessage(
                String(localized: "Only groups you have fully reviewed will be affected. Unreviewed groups stay untouched. ", bundle: .module) + Self.trashCommitMessage(
                    byteCount: sessionStore.preparedCommitPlan?.totalBytes ?? bytes,
                    availableCapacity: deduplicateVolumeAvailableCapacity
                ),
                fullyMarkedGroupCount: fullyMarkedCount
            ))
        }
    }

    /// Free removals left on the dedupe meter; nil when the allowance does not apply or is not known.
    private var dedupeAllowanceRemaining: Int? {
        TrialRemaining.value(
            status: trialStatusStore.status,
            meter: .dedupe,
            isAppStoreChannel: appState.isAppStoreChannel
        )
    }

    /// The free removal batch and the allowance it was cut from, when the reviewed
    /// plan is larger than what is left and a whole-group batch fits.
    private func freeBatchFooterOffer(toDelete: Int) -> (remaining: Int, batch: FreeDedupeBatch)? {
        guard let remaining = dedupeAllowanceRemaining,
              DeduplicateFooterCopy.showsFreeRemoval(remaining: remaining, reviewedCount: toDelete),
              let batch = sessionStore.freeBatchOffer(remaining: remaining) else { return nil }
        return (remaining, batch)
    }

    /// Freezes the free batch and opens the first confirmation dialog. Nothing is
    /// moved to the Trash until that dialog is confirmed. The store refuses to prepare
    /// while a commit is running, and remembers the deferred count for the summary.
    private func openFreeBatchConfirmation(remaining: Int) {
        guard sessionStore.prepareFreeBatchCommitPlan(remaining: remaining) != nil else { return }
        showingCommitConfirmation = true
    }

    /// The unlock sheet's "Move … Free" asks the store for a confirmation; the dialog opens here.
    private func handleFreeBatchConfirmationRequest() {
        guard sessionStore.wantsFreeBatchConfirmation else { return }
        sessionStore.wantsFreeBatchConfirmation = false
        guard let remaining = dedupeAllowanceRemaining else { return }
        openFreeBatchConfirmation(remaining: remaining)
    }

    private struct QuickReviewRequest: Identifiable {
        let lane: DeduplicateReviewLane
        var id: DeduplicateReviewLane { lane }
    }

    private func openQuickReview(_ lane: DeduplicateReviewLane) {
        quickReview = QuickReviewRequest(lane: lane)
    }

    private var reviewedCommitDialogTitle: String {
        let count = DeduplicateFooterCopy.confirmationFileCount(for: sessionStore)
        let reviewed = sessionStore.reviewedClusters.count
        if count == 0 {
            return String(localized: "No deletions in reviewed groups", bundle: .module)
        }
        let files = count == 1 ? String(localized: "1 file", bundle: .module) : String(localized: "\(String(count.formatted())) files", bundle: .module)
        let groups = reviewed == 1 ? String(localized: "1 reviewed group", bundle: .module) : String(localized: "\(String(reviewed.formatted())) reviewed groups", bundle: .module)
        return String(localized: "Move \(files) from \(groups) to Trash?", bundle: .module)
    }

    private var deduplicateVolumeAvailableCapacity: Int64? {
        guard !appState.deduplicateDestinationPath.isEmpty else { return nil }
        return try? URL(fileURLWithPath: appState.deduplicateDestinationPath)
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }

    private func commitFooterWide(toDelete: Int, bytes: Int64, hardDelete: Bool, editedVersionsKept: Int, protectedKept: Int) -> some View {
        HStack(spacing: DesignTokens.Spacing.md) {
            commitFooterStatus(toDelete: toDelete, bytes: bytes, hardDelete: hardDelete, editedVersionsKept: editedVersionsKept, protectedKept: protectedKept)
            Spacer()
            commitFooterButtons(toDelete: toDelete, density: .full)
        }
    }

    private func commitFooterMedium(toDelete: Int, bytes: Int64, hardDelete: Bool, editedVersionsKept: Int, protectedKept: Int) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            commitFooterStatus(toDelete: toDelete, bytes: bytes, hardDelete: hardDelete, editedVersionsKept: editedVersionsKept, protectedKept: protectedKept)
            HStack {
                Spacer(minLength: 0)
                commitFooterButtons(toDelete: toDelete, density: .full)
            }
        }
    }

    private func commitFooterCompact(toDelete: Int, bytes: Int64, hardDelete: Bool, editedVersionsKept: Int, protectedKept: Int) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            commitFooterStatus(toDelete: toDelete, bytes: bytes, hardDelete: hardDelete, editedVersionsKept: editedVersionsKept, protectedKept: protectedKept)
            HStack(spacing: DesignTokens.Spacing.sm) {
                Spacer(minLength: 0)
                commitFooterButtons(toDelete: toDelete, density: .compact)
            }
        }
    }

    @ViewBuilder
    private func commitFooterStatus(toDelete: Int, bytes: Int64, hardDelete: Bool, editedVersionsKept: Int, protectedKept: Int) -> some View {
        let reviewedCount = sessionStore.reviewedClusters.count
        let suggestedCount = max(0, sessionStore.clusters.count - reviewedCount)
        // Beside a free-batch button the status counts that batch, not the whole reviewed plan.
        let counts = DeduplicateFooterCopy.statusCounts(
            reviewedFileCount: toDelete,
            reviewedBytes: bytes,
            freeBatch: freeBatchFooterOffer(toDelete: toDelete)?.batch
        )
        let isRemovalPaused = sessionStore.protectionBlock != nil
        let title = Self.commitFooterTitle(fileCount: counts.files, hardDelete: hardDelete, isRemovalPaused: isRemovalPaused)
        let detail = Self.commitFooterDetail(byteCount: counts.bytes, hardDelete: hardDelete, isRemovalPaused: isRemovalPaused)
        let reviewed = reviewedCount == 1
            ? String(localized: "1 group reviewed", bundle: .module)
            : String(localized: "\(reviewedCount) groups reviewed", bundle: .module)
        let reviewProgress = String(localized: "\(reviewed) · \(suggestedCount) still suggested", bundle: .module)
        VStack(alignment: .leading, spacing: 2) {
            Text(LocalizedStringKey(title), bundle: .module)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                .lineLimit(2)
            Text(LocalizedStringKey(detail), bundle: .module)
                .font(.body.weight(.medium))
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                .lineLimit(2)
            ForEach(Self.keptNotes(editedVersionsKept: editedVersionsKept, protectedKept: protectedKept)) { note in
                keptNoteText(note)
            }
            Text(reviewProgress)
                .font(.caption)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                .lineLimit(1)
            if let notice = DeduplicateFooterCopy.fullyMarkedNotice(groupCount: sessionStore.fullyMarkedClusterIDs.count) {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func keptNoteText(_ note: KeptNote) -> some View {
        let text = Text(note.text)
            .font(.caption)
            .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
            .lineLimit(note.lineLimit)
            .fixedSize(horizontal: false, vertical: note.lineLimit == nil)
        if let identifier = note.accessibilityIdentifier {
            text.accessibilityIdentifier(identifier)
        } else {
            text
        }
    }

    @ViewBuilder
    private func commitFooterButtons(
        toDelete: Int,
        density: CommitFooterButtonDensity
    ) -> some View {
        switch density {
        case .full:
            VStack(alignment: .trailing, spacing: DesignTokens.Spacing.xs) {
                HStack(spacing: DesignTokens.Spacing.sm) {
                    commitFooterSecondaryButtons(density: density)
                }
                .fixedSize(horizontal: true, vertical: false)

                HStack(spacing: DesignTokens.Spacing.sm) {
                    commitFooterPrimaryButtons(toDelete: toDelete, density: density)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)
        case .compact:
            VStack(alignment: .trailing, spacing: DesignTokens.Spacing.xs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    commitFooterSecondaryButtons(density: density)
                }
                .fixedSize(horizontal: true, vertical: false)

                HStack(spacing: DesignTokens.Spacing.xs) {
                    commitFooterPrimaryButtons(toDelete: toDelete, density: density)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    @ViewBuilder
    private func commitFooterSecondaryButtons(
        density: CommitFooterButtonDensity
    ) -> some View {
        Menu {
            Button("Change Folder") {
                abandonReview()
            }
            .accessibilityIdentifier(AccessibilityIdentifiers.dedupeReviewChangeFolderButton)

            Button("Adjust Settings") {
                pauseReviewAndOpenSettings()
            }
            .accessibilityIdentifier(AccessibilityIdentifiers.dedupeReviewSettingsButton)

            Divider()

            Button("Quick Review") {
                openQuickReview(DeduplicateFooterCopy.menuQuickReviewLane(
                    nearlyIdenticalGroups: sessionStore.laneSummaries[.nearlyIdentical]?.groups ?? 0
                ))
            }
            .accessibilityIdentifier(AccessibilityIdentifiers.dedupeRapidTriageButton)

            let identicalGroups = sessionStore.laneSummaries[.identical]?.groups ?? 0
            if identicalGroups > 0 {
                Button(DeduplicateFooterCopy.acceptIdenticalMenuTitle(groupCount: identicalGroups)) {
                    DeduplicateFooterCopy.acceptIdenticalCopies(in: sessionStore)
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .accessibilityLabel("Accept identical copies")
                .accessibilityIdentifier(AccessibilityIdentifiers.dedupeAcceptHighConfidenceButton)
                .accessibilityHint(Text(LocalizedStringKey(DeduplicateFooterCopy.acceptIdenticalHelp), bundle: .module))
                .popoverTip(AcceptSafeSuggestionsTip(), arrowEdge: .bottom)
            }

            let reviewedCount = sessionStore.reviewedClusters.count
            if reviewedCount > 0 {
                Divider()
                Button(reviewedCount == 1
                    ? String(localized: "Move Reviewed to Trash (1 group)", bundle: .module)
                    : String(localized: "Move Reviewed to Trash (\(String(reviewedCount.formatted())) groups)", bundle: .module)) {
                    sessionStore.prepareReviewedCommitPlan()
                    showingCommitReviewedConfirmation = true
                }
                .disabled(sessionStore.protectionBlock != nil)
                .accessibilityIdentifier(AccessibilityIdentifiers.dedupeCommitReviewedButton)
            }
        } label: {
            Label("Options", systemImage: "ellipsis.circle")
        }
        .accessibilityIdentifier(AccessibilityIdentifiers.dedupeReviewActionsMenu)
        .accessibilityActionsMenu(
            label: "Review options",
            hint: "Change folder, adjust settings, quick review, or commit reviewed duplicate groups."
        )
        .sheet(item: $quickReview) { request in
            let reviewClusters = QuickReviewScope.clusters(
                in: request.lane,
                from: sessionStore.clusters,
                reviewedIDs: sessionStore.approvedClusterIDs,
                laneOf: sessionStore.lane(for:)
            )
            RapidTriageView(
                sessionStore: sessionStore,
                thumbnailLoader: thumbnailLoader,
                lane: request.lane,
                clustersToReview: reviewClusters
            )
        }
    }

    @ViewBuilder
    private func commitFooterPrimaryButtons(
        toDelete: Int,
        density: CommitFooterButtonDensity
    ) -> some View {
        Button(density.acceptAllTitle) {
            DeduplicateFooterCopy.acceptIdenticalCopies(in: sessionStore)
        }
        .keyboardShortcut(.return, modifiers: [.command, .shift])
        .buttonStyle(.borderedMicroDelight)
        .fixedSize()
        .disabled(!DeduplicateFooterCopy.hasIdenticalCopiesToAccept(in: sessionStore))
        .help(Text(LocalizedStringKey(DeduplicateFooterCopy.acceptIdenticalHelp), bundle: .module))
        .accessibilityLabel("Accept identical copies")
        .accessibilityIdentifier(AccessibilityIdentifiers.dedupeAcceptAllSuggestionsButton)
        .accessibilityHint(Text(LocalizedStringKey(DeduplicateFooterCopy.acceptIdenticalHelp), bundle: .module))

        Spacer().frame(width: DesignTokens.Spacing.lg)

        if let free = freeBatchFooterOffer(toDelete: toDelete) {
            Button(DeduplicateFooterCopy.unlockAllTitle(count: toDelete)) {
                appState.requestUnlockForDuplicates(requested: toDelete, remaining: free.remaining)
            }
            .buttonStyle(.borderedMicroDelight)
            .fixedSize()
            .disabled(sessionStore.status == .committing)
            .accessibilityIdentifier(AccessibilityIdentifiers.dedupeUnlockAll)

            Button(DeduplicateFooterCopy.freeBatchCommitTitle(fileCount: free.batch.plan.count), role: .destructive) {
                openFreeBatchConfirmation(remaining: free.remaining)
            }
            .keyboardShortcut(.return, modifiers: .command)
            .buttonStyle(.prominentMicroDelight(role: .destructive))
            .fixedSize()
            .disabled(sessionStore.status == .committing || sessionStore.protectionBlock != nil)
            .accessibilityIdentifier(AccessibilityIdentifiers.dedupeFreeBatchCommit)
            .accessibilityHint("Moves the files from whole groups to the Trash after confirmation")
        } else {
            Button(density.commitTitle(fileCount: toDelete), role: .destructive) {
                sessionStore.prepareReviewedCommitPlan()
                showingCommitConfirmation = true
            }
            .keyboardShortcut(.return, modifiers: .command)
            .buttonStyle(.prominentMicroDelight(role: .destructive))
            .fixedSize()
            .disabled(toDelete == 0 || sessionStore.status == .committing || sessionStore.protectionBlock != nil)
            .accessibilityIdentifier(AccessibilityIdentifiers.dedupeCommitButton)
            .accessibilityHint("Moves the selected files to the Trash after confirmation")
        }
    }

    // MARK: - Completed

    private var completedView: some View {
        let copy = Self.completedStatusCopy(
            for: sessionStore.commitSummary,
            deferredFileCount: sessionStore.freeBatchDeferredFileCount,
            recordIsIncomplete: sessionStore.commitRecordIsIncomplete
        )
        return DeduplicateStatusView(
            style: .success,
            title: String(localized: "Deduplicate complete", bundle: .module),
            message: copy.message,
            warning: copy.warning,
            primary: {
                Button("Close") {
                    resetDeduplicate()
                }
                .buttonStyle(.prominentMicroDelight)
            },
            secondary: {
                HStack(spacing: DesignTokens.Spacing.sm) {
                    Button("Open History") {
                        Task { await appState.openDeduplicateRunHistory() }
                    }
                    .buttonStyle(.borderedMicroDelight)
                    .accessibilityIdentifier(AccessibilityIdentifiers.dedupeOpenRunHistoryButton)

                    Button("Scan Again") {
                        startScan()
                    }
                    .buttonStyle(.borderedMicroDelight)
                }
            }
        )
    }

    /// In-flight Run-History revert. Distinct from `scanningView` so the
    /// copy can say "Restoring …" instead of "Scanning". The empty
    /// cluster list intentionally never appears here — revert doesn't
    /// produce clusters.
    private var revertingView: some View {
        DeduplicateStatusView<EmptyView, EmptyView>(
            style: .progress,
            title: String(localized: "Restoring files from Trash…", bundle: .module),
            detail: Self.progressDetail(completed: sessionStore.phaseCompleted, total: sessionStore.phaseTotal)
        )
    }

    /// Run-History revert finished. Distinct from `completedView` —
    /// dedupe revert restores files, it does not delete them, so the
    /// copy must not read "Removed N · reclaimed N MB".
    private var revertedView: some View {
        let copy = Self.revertedStatusCopy(for: sessionStore.commitSummary)
        let headline = Self.revertedHeadline(for: sessionStore.commitSummary)
        return DeduplicateStatusView(
            style: headline.isSuccess ? .restored : .warning,
            title: headline.title,
            message: copy.message,
            warning: copy.warning,
            primary: {
                Button("Done") {
                    resetDeduplicate()
                }
                .buttonStyle(.prominentMicroDelight)
            }
        )
    }

    private func failureView(message: String) -> some View {
        DeduplicateStatusView(
            style: .warning,
            title: String(localized: "Deduplicate failed", bundle: .module),
            message: message,
            primary: {
                Button("Try Again") {
                    resetDeduplicate()
                }
                .buttonStyle(.prominentMicroDelight)
            }
        )
    }

    // MARK: - Helpers

    private var visibleReviewClusters: [DuplicateCluster] {
        DedupeReviewOrder.sorted(
            DedupeClusterConfidenceFilter.filtered(sessionStore.clusters, by: confidenceFilter)
        )
    }

    private var focusedCluster: DuplicateCluster? {
        let clusters = visibleReviewClusters
        guard let id = focusedClusterID else { return clusters.first }
        return clusters.first { $0.id == id } ?? clusters.first
    }

    @ViewBuilder
    private var restoredReviewBanner: some View {
        if let restoration = sessionStore.restoredReview,
           dismissedRestoredReviewSavedAt != restoration.savedAt {
            DeduplicateRestoredReviewBanner(
                restoration: restoration,
                onDismiss: { dismissedRestoredReviewSavedAt = restoration.savedAt }
            )
        }
    }

    /// Selects the cluster the user was on when the review was saved, once per restore.
    private func applyRestoredFocus() {
        guard !hasAppliedRestoredFocus,
              sessionStore.restoredReview != nil,
              let id = sessionStore.reviewFocusClusterID,
              let cluster = visibleReviewClusters.first(where: { $0.id == id })
        else { return }
        hasAppliedRestoredFocus = true
        focusedClusterID = id
        focusedMemberPath = cluster.members.first?.path
        accessibilityFocusedClusterID = id
    }

    private func alignFocusWithVisibleClusters() {
        let clusters = visibleReviewClusters
        guard let first = clusters.first else {
            focusedClusterID = nil
            focusedMemberPath = nil
            accessibilityFocusedClusterID = nil
            return
        }
        guard let currentID = focusedClusterID,
              let current = clusters.first(where: { $0.id == currentID }) else {
            focusedClusterID = first.id
            focusedMemberPath = first.members.first?.path
            accessibilityFocusedClusterID = first.id
            return
        }
        if focusedMemberPath == nil || !current.members.contains(where: { $0.path == focusedMemberPath }) {
            focusedMemberPath = current.members.first?.path
        }
        accessibilityFocusedClusterID = currentID
    }

    private func advanceToNextCluster() {
        let clusters = visibleReviewClusters
        guard let currentID = focusedClusterID,
              let currentIndex = clusters.firstIndex(where: { $0.id == currentID }),
              currentIndex + 1 < clusters.count else { return }
        let next = clusters[currentIndex + 1]
        focusedClusterID = next.id
        focusedMemberPath = next.members.first?.path
        accessibilityFocusedClusterID = next.id
    }

    private func navigateCluster(by delta: Int) {
        let clusters = visibleReviewClusters
        let currentIndex = focusedClusterID.flatMap { id in
            clusters.firstIndex { $0.id == id }
        }
        guard let nextIndex = DedupeReviewKeyboard.clusterIndex(
            afterMoving: delta,
            from: currentIndex,
            count: clusters.count
        ) else { return }
        let next = clusters[nextIndex]
        focusedClusterID = next.id
        focusedMemberPath = next.members.first?.path
        accessibilityFocusedClusterID = next.id
    }

    private var currentDeduplicateConfiguration: DeduplicateConfiguration? {
        let destination = appState.deduplicateDestinationPath
        guard !destination.isEmpty else { return nil }
        return preferencesStore.makeDeduplicateConfiguration(
            destinationPath: destination,
            folderRules: appState.deduplicateFolderRules
        )
    }

    private var canResumePausedReview: Bool {
        guard let configuration = currentDeduplicateConfiguration else { return false }
        return sessionStore.pausedReviewMatches(configuration: configuration)
    }

    private func startScan() {
        didOnboardDeduplicate = true
        appState.startDeduplicateScan()
    }

    private func resetDeduplicate() {
        appState.resetDeduplicate()
    }

    private func refreshSavedReview() {
        let path = appState.deduplicateDestinationPath
        guard !path.isEmpty else { return }
        sessionStore.refreshSavedReview(folderPath: path)
    }

    private func discardSavedReview() {
        sessionStore.discardSavedReview(folderPath: appState.deduplicateDestinationPath)
    }

    private func abandonReview() {
        focusedClusterID = nil
        focusedMemberPath = nil
        resetDeduplicate()
    }

    private func pauseReviewAndOpenSettings() {
        sessionStore.pauseReview()
        appState.openSettingsWindow()
    }

    private func resumePausedReview() {
        guard canResumePausedReview else { return }
        appState.resumePausedDeduplicateReview()
        alignFocusWithVisibleClusters()
    }

    private var sideBySideComparisonPaths: (left: String, right: String)? {
        guard let cluster = focusedCluster,
              let pair = cluster.comparisonMembers(focusedPath: focusedMemberPath, isSuggestedKeeper: {
                  sessionStore.isSuggestedKeeper($0, in: cluster)
              }) else { return nil }
        return (left: pair.left.path, right: pair.right.path)
    }

    private static func formattedDuration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.minute, .second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: seconds) ?? "\(Int(seconds))s"
    }

    static func emptyResultsMessage(_ summary: DeduplicateSummary) -> String {
        let count = summary.totalCandidatesScanned
        var parts = [count == 1
            ? String(localized: "Scanned 1 file in \(formattedDuration(summary.scanDuration)). No duplicate groups found.", bundle: .module)
            : String(localized: "Scanned \(String(count.formatted())) files in \(formattedDuration(summary.scanDuration)). No duplicate groups found.", bundle: .module)]
        if let note = videoAnalysisNote(for: summary) {
            parts.append(note)
        }
        return parts.joined(separator: " ")
    }

    static func videoAnalysisNote(for summary: DeduplicateSummary?) -> String? {
        guard let metrics = summary?.videoPerceptualMetrics else { return nil }
        var parts: [String] = []
        if metrics.analyzed > 0 {
            parts.append(metrics.analyzed == 1
                ? String(localized: "1 video analyzed", bundle: .module)
                : String(localized: "\(String(metrics.analyzed)) videos analyzed", bundle: .module))
        }
        if metrics.prefilteredNoNeighbor > 0 {
            parts.append(String(localized: "\(String(metrics.prefilteredNoNeighbor)) had no plausible visual-match candidate", bundle: .module))
        }
        let unavailable = metrics.unsupported + metrics.decodeFailed
        if unavailable > 0 {
            parts.append(String(localized: "\(String(unavailable)) could not be decoded", bundle: .module))
        }
        if metrics.insufficientVisualEvidence > 0 {
            parts.append(String(localized: "\(String(metrics.insufficientVisualEvidence)) lacked enough visual detail", bundle: .module))
        }
        if metrics.deferredPendingExactCleanup > 0 {
            parts.append(String(localized: "\(String(metrics.deferredPendingExactCleanup)) deferred until exact duplicates are cleaned", bundle: .module))
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ") + "."
    }

    static func trashCommitMessage(byteCount: Int64, availableCapacity: Int64?) -> String {
        var parts = [
            String(localized: "Files will move to the macOS Trash.", bundle: .module),
            String(localized: "Storage is not reclaimed until Trash is emptied, and History cannot restore files after that.", bundle: .module)
        ]
        let largeSelectionThreshold: Int64 = 10 * 1_000_000_000
        if byteCount >= largeSelectionThreshold {
            parts.append(String(localized: "This selection uses \(ByteSizeText.string(byteCount)).", bundle: .module))
        }
        if let availableCapacity, availableCapacity < 5 * 1_000_000_000 {
            parts.append(String(localized: "This volume has only \(ByteSizeText.string(availableCapacity)) available; moving files to Trash will not increase it.", bundle: .module))
        }
        return parts.joined(separator: " ")
    }
}

struct DeduplicateStatusCopy: Equatable {
    var message: String?
    var warning: String?
}

extension DeduplicateView {
    /// Title for the in-flight commit progress surface. Falls back to a
    /// count-free phrase before the executor's `.started` event reports the
    /// total, then reads "Moving N files to Trash…" once it lands.
    /// "12 of 480" progress line, or nil before the total is known. The
    /// template is looked up first and filled in afterwards so German can
    /// translate it ("12 von 480").
    static func progressDetail(completed: Int, total: Int, bundle: Bundle = .module) -> String? {
        guard total > 0 else { return nil }
        return AppLocalization.format(
            "%@ of %@",
            completed.formatted(),
            total.formatted(),
            bundle: bundle
        )
    }

    static func committingTitle(fileCount: Int) -> String {
        if fileCount == 1 { return String(localized: "Moving 1 file to Trash…", bundle: .module) }
        return fileCount > 0
            ? String(localized: "Moving \(String(fileCount.formatted())) files to Trash…", bundle: .module)
            : String(localized: "Moving files to Trash…", bundle: .module)
    }

    static func commitFooterTitle(fileCount: Int, hardDelete: Bool, isRemovalPaused: Bool = false) -> String {
        // A blocked plan is empty however many groups were accepted.
        if isRemovalPaused {
            return String(localized: "Removal is paused", bundle: .module)
        }
        guard fileCount > 0 else {
            return String(localized: "Nothing will move to Trash yet", bundle: .module)
        }
        return fileCount == 1
            ? String(localized: "1 file will be moved to Trash", bundle: .module)
            : String(localized: "\(fileCount) files will be moved to Trash", bundle: .module)
    }

    /// Footer line for INV-31: edited versions that stay while their original
    /// goes to Trash. `nil` when there are none.
    static func editedVersionsKeptLine(count: Int) -> String? {
        guard count > 0 else { return nil }
        return count == 1
            ? AppLocalization.string("1 edited version kept", bundle: .module)
            : AppLocalization.format("%@ edited versions kept", count.formatted(), bundle: .module)
    }

    /// Footer line for INV-35: files kept only because of protected folders. `nil` when none were;
    /// the count is the store's `reviewedProtectionKeptCount(reviewedPlan:)` and is never computed here.
    static func protectedKeptLine(count: Int) -> String? {
        ProtectedFoldersCopy.keptNote(count: count)
    }

    /// One line under the footer counts that says what was kept and why.
    struct KeptNote: Identifiable, Equatable {
        let id: String
        let text: String
        /// nil for the INV-31 line, which has none.
        let accessibilityIdentifier: String?
        let lineLimit: Int?
    }

    /// The kept-file lines in the order they are drawn: edited versions (INV-31), then files kept
    /// because of protected folders (INV-35). Each is absent at zero.
    static func keptNotes(editedVersionsKept: Int, protectedKept: Int) -> [KeptNote] {
        var notes: [KeptNote] = []
        if let edited = editedVersionsKeptLine(count: editedVersionsKept) {
            notes.append(KeptNote(id: "editedVersions", text: edited, accessibilityIdentifier: nil, lineLimit: 1))
        }
        if let protected = protectedKeptLine(count: protectedKept) {
            notes.append(KeptNote(
                id: "protectedFiles",
                text: protected,
                accessibilityIdentifier: AccessibilityIdentifiers.dedupeProtectedKeptNote,
                lineLimit: nil
            ))
        }
        return notes
    }

    static func commitFooterDetail(byteCount: Int64, hardDelete: Bool, isRemovalPaused: Bool = false) -> String {
        if isRemovalPaused {
            return String(localized: "Your choices are kept.", bundle: .module)
        }
        guard byteCount > 0 else {
            // ByteCountFormatter renders 0 as the words "Zero KB" — guide the
            // user toward the next step instead of printing that.
            return String(localized: "Accept a group's suggestion to select its extra copies.", bundle: .module)
        }
        let formattedBytes = DeduplicateByteCount.string(byteCount)
        return String(localized: "≈ \(formattedBytes) recoverable", bundle: .module)
    }

    static func completedStatusCopy(
        for summary: DeduplicateCommitSummary?, deferredFileCount: Int? = nil, recordIsIncomplete: Bool = false
    ) -> DeduplicateStatusCopy {
        guard let summary else {
            return DeduplicateStatusCopy(message: nil, warning: nil)
        }

        let moved = summary.deletedCount == 1
            ? String(localized: "Moved 1 file to Trash", bundle: .module)
            : String(localized: "Moved \(summary.deletedCount) files to Trash", bundle: .module)
        let failed = recordIsIncomplete
            ? String(localized: "The record of this cleanup could not be completed, so some files may need your attention. Open History to check.", bundle: .module)
            : summary.failedCount == 1
            ? String(localized: "1 item could not be moved to the Trash and was not deleted.", bundle: .module)
            : String(localized: "\(summary.failedCount) items could not be moved to the Trash and were not deleted.", bundle: .module)
        let recovered = String(localized: "\(moved) · \(DeduplicateByteCount.string(summary.bytesReclaimed)) recoverable", bundle: .module)
        return DeduplicateStatusCopy(
            message: (deferredFileCount ?? 0) > 0
                ? recovered + "\n" + DeduplicateFooterCopy.waitingLine(deferredFileCount: deferredFileCount ?? 0)
                : recovered,
            warning: summary.failedCount > 0 || recordIsIncomplete
                ? failed
                : nil
        )
    }

    /// Only a restore that moved files back and lost none reads as a success.
    static func revertedHeadline(for summary: DeduplicateCommitSummary?) -> (title: String, isSuccess: Bool) {
        guard let summary else {
            return (String(localized: "Files restored from Trash", bundle: .module), true)
        }
        switch (summary.deletedCount > 0, summary.failedCount > 0) {
        case (true, false): return (String(localized: "Files restored from Trash", bundle: .module), true)
        case (true, true): return (String(localized: "Some files were restored", bundle: .module), false)
        case (false, true): return (String(localized: "Nothing was restored", bundle: .module), false)
        case (false, false): return (String(localized: "Nothing to restore", bundle: .module), false)
        }
    }

    static func revertedStatusCopy(for summary: DeduplicateCommitSummary?) -> DeduplicateStatusCopy {
        guard let summary else {
            return DeduplicateStatusCopy(message: nil, warning: nil)
        }

        let restored = summary.deletedCount == 1
            ? String(localized: "Restored 1 file", bundle: .module)
            : String(localized: "Restored \(summary.deletedCount) files", bundle: .module)
        let failed = summary.failedCount == 1
            ? String(localized: "1 item could not be restored and was left as it is.", bundle: .module)
            : String(localized: "\(summary.failedCount) items could not be restored and were left as they are.", bundle: .module)
        let message: String?
        if summary.deletedCount > 0 {
            message = String(localized: "\(restored) · \(DeduplicateByteCount.string(summary.bytesReclaimed)) returned to the destination", bundle: .module)
        } else if summary.failedCount == 0 {
            message = String(localized: "There was nothing left to move back from the Trash.", bundle: .module)
        } else {
            message = nil
        }
        return DeduplicateStatusCopy(
            message: message,
            warning: summary.failedCount > 0
                ? failed
                : nil
        )
    }
}

enum DeduplicateReviewLayout {
    enum Mode: Equatable {
        case wide
        case compact
    }

    static func mode(forWidth width: CGFloat) -> Mode {
        width >= DesignTokens.DeduplicateLayout.reviewWideBreakpoint ? .wide : .compact
    }

    /// Height of the group list in the stacked layout, from the height the
    /// review body really has: what is left below the restored-review banner and
    /// the lanes bar and above the commit footer. The result is clamped last, so
    /// it always stays within `compactClusterListMinHeight...MaxHeight`. It
    /// leaves the preview `compactPreviewMinHeight` wherever the body is tall
    /// enough for both minimums.
    static func compactClusterListHeight(forBodyHeight height: CGFloat) -> CGFloat {
        let minimum = DesignTokens.DeduplicateLayout.compactClusterListMinHeight
        let maximum = DesignTokens.DeduplicateLayout.compactClusterListMaxHeight
        let preferred = min(max(height * 0.32, minimum), maximum)
        let leavingPreviewItsFloor = height - dividerHeight - DesignTokens.DeduplicateLayout.compactPreviewMinHeight
        return max(minimum, min(preferred, leavingPreviewItsFloor))
    }

    /// The one-point `Divider` between the list and the preview.
    private static let dividerHeight: CGFloat = 1
}

enum CommitFooterButtonDensity {
    case full
    case compact

    var acceptAllTitle: String {
        switch self {
        case .full: return String(localized: "Accept Identical Copies", bundle: .module)
        case .compact: return String(localized: "Accept Identical", bundle: .module)
        }
    }

    var changeFolderTitle: String {
        switch self {
        case .full: return String(localized: "Change Folder", bundle: .module)
        case .compact: return String(localized: "Folder", bundle: .module)
        }
    }

    var settingsTitle: String {
        switch self {
        case .full: return String(localized: "Adjust Settings", bundle: .module)
        case .compact: return String(localized: "Settings", bundle: .module)
        }
    }

    func commitTitle(fileCount: Int) -> String {
        switch self {
        case .full:
            if fileCount == 1 { return String(localized: "Move 1 File to Trash", bundle: .module) }
            return fileCount > 0
                ? String(localized: "Move \(String(fileCount.formatted())) Files to Trash", bundle: .module)
                : String(localized: "Move to Trash", bundle: .module)
        case .compact:
            return String(localized: "Move to Trash", bundle: .module)
        }
    }
}

struct DeduplicateNavigationTitle: ViewModifier {
    let title: String

    /// The review drops its title (#127). With the macOS 26 SDK on macOS 26 or
    /// later an absent title falls back to the app's name, so the review read
    /// "Chronoframe" (chronoframe-planning#71); there it keeps "Deduplicate".
    static func title(isShowingReview: Bool, emptyTitleFallsBackToAppName: Bool) -> String {
        isShowingReview && !emptyTitleFallsBackToAppName ? "" : "Deduplicate"
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if title.isEmpty {
            content
        } else {
            content.navigationTitle(Text(LocalizedStringKey(title), bundle: .module))
        }
    }
}

/// Content of the Deduplicate destination card. Hosted twice inside a
/// `ViewThatFits` (horizontal vs vertical) so the layout adapts to a
/// narrow main column. The `Reveal` and `Use Organize Destination`
/// buttons appear only when a dedicated dedupe folder is set; otherwise
/// the card just shows the fallback (Organize destination) and the
/// `Choose Folder…` action.
private struct DeduplicateDestinationCardContent: View {
    @ObservedObject var appState: AppState
    // The displayed path/helper come from `appState.deduplicateDestinationPath`,
    // a computed property that falls back through three stores:
    // preferencesStore (dedicated dedupe folder) → setupStore (Organize
    // destination) → historyStore (last organized root). Observe all three
    // directly so the card re-renders when any of them changes — SwiftUI can't
    // follow the dependency through `appState`'s computed properties.
    @ObservedObject var preferencesStore: PreferencesStore
    @ObservedObject var setupStore: SetupStore
    @ObservedObject var historyStore: HistoryStore
    let isVertical: Bool

    var body: some View {
        if isVertical {
            VStack(alignment: .leading, spacing: 12) {
                pathView
                actionRow
            }
        } else {
            HStack(alignment: .top, spacing: 12) {
                pathView
                Spacer(minLength: 12)
                actionRow
            }
        }
    }

    private var pathView: some View {
        PathValueView(
            title: "Scan Folder",
            value: appState.deduplicateDestinationPath,
            helper: appState.deduplicateDestinationHelper
        )
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button("Choose Folder…") {
                Task { await appState.chooseDeduplicateDestinationFolder() }
            }
            .accessibilityHint("Opens a folder picker for Deduplicate scans")

            if appState.hasDedicatedDeduplicateDestinationPath {
                Menu {
                    Button("Reveal in Finder") {
                        appState.revealDeduplicateDestinationInFinder()
                    }
                    Button("Scan the Organize Destination Instead") {
                        appState.clearDeduplicateDestinationFolder()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .accessibilityLabel("More destination actions")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityActionsMenu(
                    label: "More destination actions",
                    hint: "Reveal this folder in Finder or use the Organize destination."
                )
            }
        }
    }
}

struct PausedReviewMetric: Equatable {
    let value: String
    let label: LocalizedStringKey
}

extension DeduplicateView {
    /// The paused card's figures. While protected folders block removal the plan
    /// is empty, so what would be removed is not shown rather than shown as zero.
    /// Counted like the footer: reviewed groups only, since a suggestion no one
    /// has looked at removes nothing.
    static func pausedReviewMetrics(for store: DeduplicateSessionStore) -> [PausedReviewMetric] {
        let groupCount = store.clusters.count
        let groups = PausedReviewMetric(value: "\(groupCount)", label: groupCount == 1 ? "group" : "groups")
        guard store.protectionBlock == nil else { return [groups] }
        let plan = store.reviewedDeletionPlan()
        return [
            groups,
            PausedReviewMetric(value: "\(plan.count)", label: "selected"),
            PausedReviewMetric(value: DeduplicateByteCount.string(plan.totalBytes), label: "recoverable"),
        ]
    }
}

private struct PausedDeduplicateReviewCard: View {
    let shownMetrics: [PausedReviewMetric]
    let settingsChanged: Bool
    let resume: () -> Void
    let discard: () -> Void

    var body: some View {
        MeridianSurfaceCard(
            style: .inner,
            tint: settingsChanged ? DesignTokens.ColorSystem.statusWarning : DesignTokens.ColorSystem.accentAction
        ) {
            ViewThatFits(in: .horizontal) {
                horizontalLayout
                verticalLayout
            }
        }
        // Without a container element, the section identifier set by the
        // caller replaces the buttons' own identifiers on macOS 15.
        .accessibilityElement(children: .contain)
    }

    private var horizontalLayout: some View {
        HStack(alignment: .center, spacing: 12) {
            label
            Spacer(minLength: 16)
            metrics
            actions
        }
    }

    private var verticalLayout: some View {
        VStack(alignment: .leading, spacing: 12) {
            label
            HStack(alignment: .center, spacing: 12) {
                metrics
                Spacer(minLength: 8)
                actions
            }
        }
    }

    private var label: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: settingsChanged ? "exclamationmark.triangle" : "rectangle.stack")
                .foregroundStyle(settingsChanged ? DesignTokens.ColorSystem.statusWarning : DesignTokens.ColorSystem.accentAction)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 3) {
                Text("Paused Scan")
                    .font(.subheadline.weight(.semibold))
                Text(LocalizedStringKey(settingsChanged ? "Settings changed since this scan." : "Ready to review."), bundle: .module)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
            }
        }
    }

    private var metrics: some View {
        HStack(spacing: 16) {
            ForEach(Array(shownMetrics.enumerated()), id: \.offset) { _, shown in
                metric(shown.value, label: shown.label)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button("Discard", role: .destructive) {
                discard()
            }
            Button("Return to Scan") {
                resume()
            }
            .buttonStyle(.borderedProminent)
            .disabled(settingsChanged)
            .accessibilityIdentifier(AccessibilityIdentifiers.dedupeResumePausedScanButton)
        }
        .fixedSize()
    }

    private func metric(_ value: String, label: LocalizedStringKey) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
            Text(label, bundle: .module)
                .font(.caption2)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
        }
    }
}

private struct DeduplicateRunHistoryRow: View {
    let record: DeduplicateFolderHistoryRecord
    let useFolder: () -> Void

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    var body: some View {
        MeridianSurfaceCard(style: .inner, tint: DesignTokens.ColorSystem.accentAction) {
            ViewThatFits(in: .horizontal) {
                horizontalLayout
                verticalLayout
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var horizontalLayout: some View {
        HStack(alignment: .center, spacing: 12) {
            folderLabel
            Spacer(minLength: 16)
            metrics
            useFolderButton
        }
    }

    private var verticalLayout: some View {
        VStack(alignment: .leading, spacing: 10) {
            folderLabel
            HStack {
                metrics
                Spacer(minLength: 8)
                useFolderButton
            }
        }
    }

    private var folderLabel: some View {
        HStack(alignment: .top, spacing: 10) {
            RecentFolderMosaic(folderPath: record.folderPath)
                .frame(width: 64, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(URL(fileURLWithPath: record.folderPath).lastPathComponent)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(record.folderPath)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("Last run \(Self.dateFormatter.string(from: record.lastRunAt))")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                if let badge = RecoveryBadgeFormatter.title(for: record.recoveryState) {
                    Text(LocalizedStringKey(badge), bundle: .module)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignTokens.ColorSystem.statusWarning)
                        .accessibilityLabel(badge)
                }
            }
        }
    }

    private var metrics: some View {
        HStack(spacing: 16) {
            metric("\(record.lastDeletedCount)", label: record.lastDeletedCount == 1 ? "file removed" : "files removed")
            metric(DeduplicateByteCount.string(record.lastBytesReclaimed), label: "saved")
            if record.runCount > 1 {
                metric("\(record.runCount)", label: LocalizedStringKey(SidebarView.runsLabel(record.runCount)))
            }
            if record.lastFailedCount > 0 {
                metric("\(record.lastFailedCount)", label: "failed")
                    .foregroundStyle(DesignTokens.ColorSystem.statusDanger)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var useFolderButton: some View {
        Button {
            useFolder()
        } label: {
            Label("Use", systemImage: "arrow.turn.down.right")
        }
        .controlSize(.small)
        .accessibilityIdentifier(AccessibilityIdentifiers.dedupeUseHistoryFolderButton)
    }

    private func metric(_ value: String, label: LocalizedStringKey) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
            Text(label, bundle: .module)
                .font(.caption2)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
        }
    }
}

/// A tiny 2x2 mosaic of the first four media files (alphabetically) in a
/// folder, rendered via QuickLook. Falls back to a folder glyph if the
/// directory is unreadable or contains no media. Each row owns its own
/// thumbnail load — these are short-lived, lightweight calls and there
/// are at most 5 history rows on screen.
private struct RecentFolderMosaic: View {
    let folderPath: String

    @State private var thumbnails: [NSImage] = []
    @State private var didAttemptLoad = false

    nonisolated private static let mediaExtensions: Set<String> = [
        "jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "gif",
        "raw", "cr2", "cr3", "nef", "arw", "dng", "orf", "rw2", "raf",
        "mov", "mp4", "m4v", "avi", "mts", "mkv"
    ]

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(DesignTokens.ColorSystem.imageStage)

            if thumbnails.isEmpty {
                Image(systemName: "folder")
                    .foregroundStyle(DesignTokens.ColorSystem.accentAction)
                    .font(.system(size: 18, weight: .regular))
            } else {
                mosaic
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(DesignTokens.ColorSystem.photoEdgeHighlight, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .task(id: folderPath) {
            guard !didAttemptLoad else { return }
            didAttemptLoad = true
            await loadThumbnails()
        }
    }

    private var mosaic: some View {
        GeometryReader { geo in
            let count = thumbnails.count
            let columns = count >= 2 ? 2 : 1
            let rows = count >= 4 ? 2 : 1
            let cellW = geo.size.width / CGFloat(columns)
            let cellH = geo.size.height / CGFloat(rows)
            VStack(spacing: 0) {
                ForEach(0..<rows, id: \.self) { r in
                    HStack(spacing: 0) {
                        ForEach(0..<columns, id: \.self) { c in
                            let index = r * columns + c
                            if index < thumbnails.count {
                                Image(nsImage: thumbnails[index])
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: cellW, height: cellH)
                                    .clipped()
                            } else {
                                Rectangle()
                                    .fill(DesignTokens.ColorSystem.imageStage)
                                    .frame(width: cellW, height: cellH)
                            }
                        }
                    }
                }
            }
        }
    }

    private func loadThumbnails() async {
        let urls = await Self.firstMediaURLs(in: folderPath, limit: 4)
        guard !urls.isEmpty else { return }
        let target = CGSize(width: 64, height: 64)
        var loaded: [NSImage] = []
        for url in urls {
            if let cg = await ThumbnailRenderer.cgImage(for: url, size: target, scale: 2) {
                loaded.append(NSImage(cgImage: cg, size: NSSize(width: 32, height: 32)))
            }
        }
        await MainActor.run { self.thumbnails = loaded }
    }

    private static func firstMediaURLs(in folderPath: String, limit: Int) async -> [URL] {
        await Task.detached(priority: .utility) { () -> [URL] in
            let dir = URL(fileURLWithPath: folderPath)
            let fm = FileManager.default
            guard let entries = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
            ) else { return [] }
            let sorted = entries
                .filter { mediaExtensions.contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            return Array(sorted.prefix(limit))
        }.value
    }
}

extension DuplicateCluster {
    func comparisonMembers(
        focusedPath: String?,
        isSuggestedKeeper: (PhotoCandidate) -> Bool
    ) -> (left: PhotoCandidate, right: PhotoCandidate)? {
        guard members.count >= 2 else { return nil }
        let keeper = members.first(where: isSuggestedKeeper) ?? members[0]
        let other: PhotoCandidate
        if let focusedPath,
           let focused = members.first(where: { $0.path == focusedPath }),
           focused.id != keeper.id {
            other = focused
        } else if let firstOther = members.first(where: { $0.id != keeper.id }) {
            other = firstOther
        } else {
            return nil
        }
        return (left: keeper, right: other)
    }
}
