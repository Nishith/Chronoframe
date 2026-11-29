#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import AppKit
import SwiftUI

struct CurrentRunView: View {
    let appState: AppState
    @ObservedObject private var runSessionStore: RunSessionStore
    @ObservedObject private var runLogStore: RunLogStore
    @ObservedObject private var historyStore: HistoryStore
    @ObservedObject private var previewReviewStore: PreviewReviewStore
    /// Observed so the free-limit lines follow the allowance as it is read and spent.
    @ObservedObject private var trialStatusStore: TrialStatusStore
    @State private var workspaceTab: RunWorkspaceTab = .overview
    @Environment(\.undoManager) private var undoManager

    init(appState: AppState) {
        self.appState = appState
        self._runSessionStore = ObservedObject(wrappedValue: appState.runSessionStore)
        self._runLogStore = ObservedObject(wrappedValue: appState.runLogStore)
        self._historyStore = ObservedObject(wrappedValue: appState.historyStore)
        self._previewReviewStore = ObservedObject(wrappedValue: appState.previewReviewStore)
        self._trialStatusStore = ObservedObject(wrappedValue: appState.trialStatusStore)
    }

    private var model: RunWorkspaceModel {
        RunWorkspaceModel(
            runSessionStore: runSessionStore,
            runLogStore: runLogStore,
            historyStore: historyStore,
            canStartRun: appState.canStartRun,
            previewReviewStore: previewReviewStore,
            photosEditedVersionCounts: appState.photosImportEditedVersionCounts,
            organizeAllowanceRemaining: TrialRemaining.value(
                status: trialStatusStore.status,
                meter: .organize,
                isAppStoreChannel: appState.isAppStoreChannel
            )
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Layout.sectionSpacing) {
                RunHeroSection(model: model, workspaceTab: $workspaceTab, appState: appState)

                if model.nextStep != nil {
                    RunNextStepCard(model: model, appState: appState)
                }

                // How much of the free allowance is left (T16). Renders nothing
                // for an unlocked customer.
                TrialIndicatorLabel(appState: appState, meter: .organize)

                if model.showsOutcomeSummary {
                    RunOutcomeSummaryCard(model: model, appState: appState)
                }

                if model.showsPreviewReview {
                    RunPreviewSummarySection(
                        model: model,
                        openReview: { workspaceTab = .review }
                    )
                }

                if model.isBlankIdle {
                    RunIdleOnboardingCard()
                } else {
                    RunTimelineView(model: model)

                    if showsNowCopying {
                        NowCopyingCard(model: model)
                    }

                    RunTickerSection(model: model)

                    RunWorkspaceShell(
                        model: model,
                        workspaceTab: $workspaceTab,
                        appState: appState,
                        previewReviewStore: previewReviewStore
                    )
                }
            }
            .padding(DesignTokens.Layout.contentPadding)
            .frame(maxWidth: DesignTokens.Layout.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .darkroom()
        .navigationTitle("Preview & Copy")
        .onAppear {
            // Bind the window's undo manager so Preview Triage edits are ⌘Z-able.
            previewReviewStore.undoManager = undoManager
        }
        .onChange(of: runSessionStore.status) { _, newValue in
            if newValue == .finished, !model.hasOutcomeIssues {
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            }
        }
        .task {
            // Drives the allowance indicator above (T16). It lives here rather
            // than in the indicator because the indicator renders nothing until
            // the status resolves, so it has no view to attach a task to at the
            // moment the first read is needed.
            await appState.refreshTrialStatusIfMetered()
        }
        .onChange(of: runSessionStore.lastRunCompletion) { _, _ in
            // A finished run moves the ledger, not the entitlement, so nothing
            // else would prompt a re-read. Covers organize, reorganize, revert.
            Task { await appState.refreshTrialStatusIfMetered() }
        }
        .task(id: runSessionStore.summary?.artifacts.previewReviewPath) {
            await previewReviewStore.load(
                artifactPath: runSessionStore.summary?.artifacts.previewReviewPath,
                destinationRoot: runSessionStore.summary?.artifacts.destinationRoot
            )
        }
    }

    private var showsNowCopying: Bool {
        switch runSessionStore.status {
        case .running, .preflighting, .finished:
            return true
        default:
            return false
        }
    }
}

private struct RunOutcomeSummaryCard: View {
    let model: RunWorkspaceModel
    let appState: AppState

    var body: some View {
        MeridianSurfaceCard(tint: model.heroState.tone.color) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Summary")
                        .scaledFont(.cardTitle)
                    Spacer()
                    Button("Open History") {
                        appState.navigate(to: .organize(.history))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                    summaryMetric("Copied", value: model.outcomeMetrics.copiedCount.formatted(), tint: DesignTokens.ColorSystem.statusSuccess)
                    summaryMetric("To Copy", value: model.outcomeMetrics.plannedCount.formatted(), tint: DesignTokens.ColorSystem.accentAction)
                    summaryMetric("Already There", value: model.outcomeMetrics.alreadyInDestinationCount.formatted(), tint: DesignTokens.ColorSystem.inkSecondary)
                    if model.outcomeMetrics.failedCount > 0 {
                        summaryMetric("Not copied", value: model.outcomeMetrics.failedCount.formatted(), tint: DesignTokens.Color.danger)
                    }
                    summaryMetric("Problems", value: "\(model.problemCount)", tint: model.issueTone.color)
                }

                ForEach(model.photosEditedSummaryLines, id: \.self) { line in
                    Text(verbatim: line)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                }

                Text(model.outcomeSummaryMessage)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            }
        }
        // A bare identifier makes an unnamed group, which the accessibility
        // audit rejects; name the group after its visible heading.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Summary")
        .accessibilityIdentifier(AccessibilityIdentifiers.runOutcomeSummaryCard)
    }

    private func summaryMetric(_ title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(LocalizedStringKey(title), bundle: .module)
                .font(.caption)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            Text(value)
                .font(.title3.monospacedDigit())
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
