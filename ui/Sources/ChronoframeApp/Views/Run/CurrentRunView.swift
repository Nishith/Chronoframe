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
    /// The idle screen shows Setup's folders and names one that can't be reached.
    @ObservedObject private var setupStore: SetupStore
    @ObservedObject private var previewReviewStore: PreviewReviewStore
    /// Observed so the free-limit lines follow the allowance as it is read and spent.
    @ObservedObject private var trialStatusStore: TrialStatusStore
    @State private var workspaceTab: RunWorkspaceTab = .overview
    /// One sheet serves "See Every File…" on the Summary card and on the
    /// failed state, so it hangs off the screen rather than either button.
    @State private var showsEveryFile = false
    @Environment(\.undoManager) private var undoManager

    init(appState: AppState) {
        self.appState = appState
        self._runSessionStore = ObservedObject(wrappedValue: appState.runSessionStore)
        self._runLogStore = ObservedObject(wrappedValue: appState.runLogStore)
        self._historyStore = ObservedObject(wrappedValue: appState.historyStore)
        self._setupStore = ObservedObject(wrappedValue: appState.setupStore)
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
            ),
            blockedSourceMessage: appState.unreachableSourceMessage,
            setupSourceRoot: setupStore.sourcePath,
            setupSourceFolders: setupStore.sourceItems.map(\.path)
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Layout.sectionSpacing) {
                RunHeroSection(model: model, workspaceTab: $workspaceTab, appState: appState)

                if model.showsSeeEveryFileAfterFailure {
                    HStack {
                        Button("See Every File…") {
                            showsEveryFile = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier(AccessibilityIdentifiers.runOutcomeSeeEveryFile)
                        Spacer()
                    }
                }

                if model.nextStep != nil {
                    RunNextStepCard(model: model, appState: appState)
                }

                // How much of the free allowance is left (T16). Renders nothing
                // for an unlocked customer.
                TrialIndicatorLabel(appState: appState, meter: .organize)

                if model.showsOutcomeSummary {
                    RunOutcomeSummaryCard(
                        model: model,
                        appState: appState,
                        undoEntry: appState.lastCopyUndoEntry,
                        showsEveryFile: $showsEveryFile
                    )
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
                    if model.showsTimeline {
                        RunTimelineView(model: model)
                    }

                    if model.context.status == .dryRunFinished {
                        RunLayoutPictureSection(model: model, appState: appState)
                    }

                    if showsNowCopying {
                        NowCopyingCard(model: model)
                    }

                    if model.showsCopyTiles {
                        RunTickerSection(model: model)
                    }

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
        .sheet(isPresented: $showsEveryFile) {
            if let recordPath = model.outcomeRecordPath {
                RunOutcomeDetailSheet(
                    appState: appState,
                    recordPath: recordPath,
                    accountingLine: model.accountingLine,
                    metrics: model.outcomeMetrics
                )
            }
        }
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
            await appState.loadPreviewReviewForCurrentRun()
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
    /// Passed in, not read from `appState` here, so the card redraws when
    /// History picks the receipt up.
    let undoEntry: RunHistoryEntry?
    /// Owned by `CurrentRunView`, which presents the sheet.
    @Binding var showsEveryFile: Bool
    @State private var pendingUndoEntry: RunHistoryEntry?

    var body: some View {
        MeridianSurfaceCard(tint: model.heroState.tone.color) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Summary")
                        .scaledFont(.cardTitle)
                    Spacer()
                    if let undoEntry {
                        Button("Undo This Copy…") {
                            pendingUndoEntry = undoEntry
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier(AccessibilityIdentifiers.runOutcomeUndoCopy)
                    }
                    if model.showsSeeEveryFile {
                        Button("See Every File…") {
                            showsEveryFile = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier(AccessibilityIdentifiers.runOutcomeSeeEveryFile)
                    }
                    Button("Open History") {
                        appState.navigate(to: .organize(.history))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let accountingLine = model.accountingLine {
                    Text(verbatim: accountingLine)
                        .scaledFont(.body)
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if showsUnlockRest {
                    Button("Unlock to Copy the Rest") {
                        appState.requestUnlockForPlan(requested: accounting.remainder, fromFinishedRun: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier(AccessibilityIdentifiers.runOutcomeUnlockRest)
                }

                if model.showsCopyTiles || model.problemCount > 0 {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                        if model.showsCopyTiles {
                            summaryMetric("Copied", value: CountText.string(model.outcomeMetrics.copiedCount), tint: DesignTokens.ColorSystem.statusSuccess)
                            summaryMetric("To Copy", value: CountText.string(model.outcomeMetrics.plannedCount), tint: DesignTokens.ColorSystem.accentAction)
                            summaryMetric("Already There", value: CountText.string(model.outcomeMetrics.alreadyInDestinationCount), tint: DesignTokens.ColorSystem.inkSecondary)
                            if model.outcomeMetrics.failedCount > 0 {
                                summaryMetric("Not copied", value: CountText.string(model.outcomeMetrics.failedCount), tint: DesignTokens.Color.danger)
                            }
                        }
                        summaryMetric("Problems", value: model.problemCountText, tint: model.issueTone.color)
                    }
                }

                ForEach(model.photosEditedSummaryLines, id: \.self) { line in
                    Text(verbatim: line)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                }

                Text(model.outcomeSummaryMessage)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)

                if model.context.status == .finished {
                    addAnotherFolder
                }
            }
        }
        // A bare identifier makes an unnamed group, which the accessibility
        // audit rejects; name the group after its visible heading.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Summary")
        .accessibilityIdentifier(AccessibilityIdentifiers.runOutcomeSummaryCard)
        .confirmationDialog(
            RunHistoryView.confirmationTitle(for: pendingUndoEntry),
            isPresented: Binding(
                get: { pendingUndoEntry != nil },
                set: { if !$0 { pendingUndoEntry = nil } }
            ),
            presenting: pendingUndoEntry
        ) { entry in
            Button(RunHistoryView.confirmationActionLabel(for: entry), role: RunHistoryView.confirmationActionRole(for: entry)) {
                appState.undoLastCopy()
                pendingUndoEntry = nil
            }
            Button("Cancel", role: .cancel) {
                pendingUndoEntry = nil
            }
        } message: { entry in
            Text(RunHistoryView.confirmationMessage(for: entry))
        }
    }

    private var accounting: RunAccounting {
        RunAccounting.finished(model.outcomeMetrics)
    }

    /// After a free copy that left photos waiting, while the free allowance is
    /// in play (FRX C-07).
    private var showsUnlockRest: Bool {
        model.context.status == .finished
            && RunAccountingText.showsUnlockRest(
                accounting,
                isFreeBatch: model.isFreeBatchCopy,
                allowanceRemaining: model.context.organizeAllowanceRemaining
            )
    }

    private var addAnotherFolder: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Have more photos somewhere else? Add that folder next. Photos already in your library are skipped.")
                .font(.caption)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Add Another Folder") {
                appState.navigate(to: .organize(.setup))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier(AccessibilityIdentifiers.runOutcomeAddFolder)
        }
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
