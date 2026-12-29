#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import SwiftUI

/// The Verify workspace: check an archive folder against what Chronoframe recorded
/// for it, see which files changed or went missing, and say which changes were on
/// purpose. It reads the folder and writes nothing into it (INV-33).
///
/// The view holds no logic of its own; every action goes through `AppState`, which
/// holds the folder's security scope for the whole call.
struct VerifyView: View {
    static let navigationTitle = "Verify"

    /// The findings filter. "All" is every row Verify shows; the rest are one kind.
    enum Filter: CaseIterable, Identifiable, Hashable {
        case all, changed, missing, couldNotCheck, notTracked

        var id: Self { self }

        /// The English text, which is also its localization key.
        var title: String {
            switch self {
            case .all: return VerifyCopy.filterAll
            case .changed: return VerifyCopy.filterChanged
            case .missing: return VerifyCopy.filterMissing
            case .couldNotCheck: return VerifyCopy.filterCouldNotCheck
            case .notTracked: return VerifyCopy.filterNotTracked
            }
        }

        func apply(to rows: [GuardianVerifyRow]) -> [GuardianVerifyRow] {
            switch self {
            case .all: return rows
            case .changed: return rows.filter { $0.kind == .changed }
            case .missing: return rows.filter { $0.kind == .missing }
            case .couldNotCheck: return rows.filter { $0.kind == .couldNotCheck }
            case .notTracked: return rows.filter { $0.kind == .notTracked }
            }
        }
    }

    /// What the block under the folder row shows.
    enum StateBlock: Equatable {
        case noFolder
        case checking
        /// Recording a folder or marking files; there is no sentence for it, only progress.
        case working
        /// Right after tracking started, until the next check's outcome replaces it (D-GVF-125).
        case tracked(GuardianVerifyTrackingResult)
        /// A check found a folder with no record at all and files that could be recorded.
        case notTrackedYet
        case summary
        /// Nothing has been checked this session, but the records know the last check.
        case lastCheck(GuardianVerifyStoredCheck)
        /// A folder is chosen and there is no check to speak of.
        case empty
    }

    /// The titles of every button, in the order they appear. Nothing here changes,
    /// replaces or recovers a file.
    static let controlTitles: [String] = [
        VerifyCopy.chooseFolderButton, VerifyCopy.checkNowButton, VerifyCopy.stopButton,
        VerifyCopy.startTrackingButton, VerifyCopy.markExpectedButton, VerifyCopy.exportButton,
    ]

    static func stateBlock(
        hasFolder: Bool,
        phase: GuardianVerifyStore.Phase,
        outcome: GuardianVerifyOutcome?,
        trackingResult: GuardianVerifyTrackingResult?,
        lastCheck: GuardianVerifyStoredCheck? = nil
    ) -> StateBlock {
        guard hasFolder else { return .noFolder }
        switch phase {
        case .noFolder: return .noFolder
        case .checking: return .checking
        case .tracking: return .working
        case .idle: break
        }
        if let outcome {
            let baseline = outcome.baseline
            if !baseline.hasBaseline, baseline.isComplete, !baseline.startTrackingPaths.isEmpty {
                return .notTrackedYet
            }
            return .summary
        }
        if let trackingResult { return .tracked(trackingResult) }
        if let lastCheck { return .lastCheck(lastCheck) }
        return .empty
    }

    /// The rows the user may select: changed and missing files, the only ones that can
    /// be marked as expected.
    static func selectablePaths(in rows: [GuardianVerifyRow]) -> Set<String> {
        Set(rows.filter { $0.kind == .changed || $0.kind == .missing }.map(\.relativePath))
    }

    /// A selection cut back to rows that may be selected.
    static func sanitizedSelection(_ proposed: Set<String>, rows: [GuardianVerifyRow]) -> Set<String> {
        proposed.intersection(selectablePaths(in: rows))
    }

    /// The scope note (C-08 A) sits in the not-tracked block and under the summary line.
    static func showsScopeNote(in block: StateBlock) -> Bool {
        switch block {
        case .notTrackedYet, .summary: return true
        case .noFolder, .checking, .working, .tracked, .lastCheck, .empty: return false
        }
    }

    static func offersStartTracking(canStartTracking: Bool, phase: GuardianVerifyStore.Phase) -> Bool {
        canStartTracking && phase == .idle
    }

    @ObservedObject var appState: AppState
    @ObservedObject private var store: GuardianVerifyStore
    @ObservedObject private var preferences: PreferencesStore
    @State private var filter: Filter = .all

    init(appState: AppState) {
        self.init(appState: appState, store: appState.verifyStore)
    }

    /// Tests host the view on a store driven by a canned engine.
    init(appState: AppState, store: GuardianVerifyStore) {
        self.appState = appState
        self._store = ObservedObject(wrappedValue: store)
        self._preferences = ObservedObject(wrappedValue: appState.preferencesStore)
    }

    // No wrapping text here takes `fixedSize(horizontal: false, vertical: true)`: the
    // window measures its minimum size at zero width, where such a line reports
    // thousands of points of height, and the split view then pushes Verify outside the
    // window (chronoframe-planning#78). A plain Text still wraps to its full height here,
    // because the findings table is the part that gives way.
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            folderRow
            stateView
                .accessibilityIdentifier(AccessibilityIdentifiers.Verify.stateBlock)
            if showsFindings, let outcome = store.outcome {
                findings(outcome)
            } else {
                Spacer(minLength: 0)
            }
            if store.libraryURL != nil {
                actionRow
                scheduleBlock
            }
            if let message = store.statusMessage {
                Text(verbatim: message)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    .accessibilityIdentifier(AccessibilityIdentifiers.Verify.statusMessage)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle(Text(LocalizedStringKey(Self.navigationTitle), bundle: .module))
        // An unconfirmed selection or dialog must not outlive the screen it belongs to:
        // while one is pending, scheduled checks wait.
        .onDisappear { store.dismissPendingInteraction() }
        // After a relaunch, say when this folder was last checked (chronoframe-planning#136).
        .task(id: "\(store.libraryIdentity?.libraryUUID ?? "")|\(store.libraryURL?.path ?? "")") {
            await store.loadLastCheck()
        }
        .confirmationDialog(
            Text(LocalizedStringKey(VerifyCopy.trackingConfirmTitle), bundle: .module),
            isPresented: $store.confirmingTracking,
            titleVisibility: .visible
        ) {
            Button {
                Task { await appState.startVerifyTracking() }
            } label: {
                Text(LocalizedStringKey(VerifyCopy.startTrackingConfirmButton), bundle: .module)
            }
            Button(role: .cancel) {} label: {
                Text(LocalizedStringKey(VerifyCopy.cancelButton), bundle: .module)
            }
        } message: {
            Text(verbatim: VerifyCopy.trackingConfirmMessage(count: Self.recordedAsTodayCount(store.outcome)))
        }
        .confirmationDialog(
            Text(LocalizedStringKey(VerifyCopy.markExpectedConfirmTitle), bundle: .module),
            isPresented: $store.confirmingMarkExpected,
            titleVisibility: .visible
        ) {
            Button {
                Task { await appState.markVerifyExpected() }
            } label: {
                Text(LocalizedStringKey(VerifyCopy.markExpectedConfirmButton), bundle: .module)
            }
            Button(role: .cancel) {} label: {
                Text(LocalizedStringKey(VerifyCopy.cancelButton), bundle: .module)
            }
        } message: {
            Text(verbatim: VerifyCopy.markExpectedConfirmMessage(count: store.selectedPaths.count))
        }
    }

    // MARK: - Folder

    private var folderRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if let url = store.libraryURL {
                Text(verbatim: url.path)
                    .scaledFont(.body, weight: .medium)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text(LocalizedStringKey(VerifyCopy.noFolder), bundle: .module)
                    .scaledFont(.body)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            }
            Spacer(minLength: 0)
            Button {
                Task { await appState.chooseVerifyFolder() }
            } label: {
                Text(LocalizedStringKey(VerifyCopy.chooseFolderButton), bundle: .module)
            }
            .disabled(store.phase == .checking || store.phase == .tracking)
            .accessibilityIdentifier(AccessibilityIdentifiers.Verify.chooseFolder)
        }
    }

    // MARK: - State

    private var currentStateBlock: StateBlock {
        Self.stateBlock(
            hasFolder: store.libraryURL != nil,
            phase: store.phase,
            outcome: store.outcome,
            trackingResult: store.trackingResult,
            lastCheck: store.lastCheck
        )
    }

    private var showsFindings: Bool {
        guard store.phase == .idle, let outcome = store.outcome else { return false }
        return !outcome.rows.isEmpty
    }

    /// The files "Start Tracking" records as they are today: the eligible ones, less
    /// those that differ from their copy receipt (recorded from the receipt instead).
    static func recordedAsTodayCount(_ outcome: GuardianVerifyOutcome?) -> Int {
        guard let outcome else { return 0 }
        return max(outcome.baseline.startTrackingPaths.count - outcome.receiptMismatchCount, 0)
    }

    @ViewBuilder
    private var stateView: some View {
        switch currentStateBlock {
        case .noFolder, .empty:
            EmptyView()
        case .checking:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(LocalizedStringKey(VerifyCopy.checking), bundle: .module)
                        .scaledFont(.body, weight: .semibold)
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                }
                Text(LocalizedStringKey(VerifyCopy.checkingNote), bundle: .module)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            }
        case .working:
            ProgressView().controlSize(.small)
        case let .tracked(result):
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: VerifyCopy.trackedLine(
                    count: result.totalTracked,
                    date: VerifyCopy.dateText(result.trackedAt)
                ))
                .scaledFont(.body)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                if result.receiptMismatches > 0 {
                    Text(verbatim: VerifyCopy.receiptMismatches(result.receiptMismatches))
                        .scaledFont(.body)
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                }
            }
        case .notTrackedYet:
            notTrackedBlock
        case .summary:
            if let outcome = store.outcome {
                summaryBlock(outcome)
            }
        case let .lastCheck(stored):
            lastCheckBlock(stored)
        }
    }

    private func lastCheckBlock(_ stored: GuardianVerifyStoredCheck) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: VerifyCopy.lastChecked(VerifyCopy.dateText(stored.checkedAt)))
                .scaledFont(.body, weight: .semibold)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
            ForEach(VerifyCopy.storedCheckLines(stored), id: \.self) { line in
                Text(verbatim: line)
                    .scaledFont(.body)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            }
            Text(verbatim: VerifyCopy.storedCheckNote(for: stored))
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
        }
    }

    private var notTrackedBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LocalizedStringKey(VerifyCopy.notTrackedTitle), bundle: .module)
                .scaledFont(.body, weight: .semibold)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
            Text(LocalizedStringKey(VerifyCopy.notTrackedBody), bundle: .module)
                .scaledFont(.body)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            if let matches = store.outcome?.receiptMatchCount, matches > 0 {
                Text(verbatim: VerifyCopy.receiptMatches(matches))
                    .scaledFont(.body)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            }
            if let mismatches = store.outcome?.receiptMismatchCount, mismatches > 0 {
                Text(verbatim: VerifyCopy.receiptMismatches(mismatches))
                    .scaledFont(.body)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
            }
            Text(LocalizedStringKey(VerifyCopy.trackingNote), bundle: .module)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            if Self.showsScopeNote(in: currentStateBlock) {
                Text(LocalizedStringKey(VerifyCopy.scopeNote), bundle: .module)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            }
        }
    }

    private func summaryBlock(_ outcome: GuardianVerifyOutcome) -> some View {
        let summary = outcome.summary
        let isAllClear = outcome.baseline.hasBaseline
            && summary.isComplete
            && summary.changed + summary.missing + summary.couldNotCheck == 0
        return VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: VerifyCopy.lastChecked(VerifyCopy.dateText(summary.checkedAt)))
                .scaledFont(.body, weight: .semibold)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
            HStack(spacing: 16) {
                Text(verbatim: VerifyCopy.unchanged(summary.unchanged))
                Text(verbatim: VerifyCopy.changed(summary.changed))
                Text(verbatim: VerifyCopy.missing(summary.missing))
                Text(verbatim: VerifyCopy.couldNotCheck(summary.couldNotCheck))
                Text(verbatim: VerifyCopy.notTracked(summary.notTracked))
            }
            .scaledFont(.body)
            .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            if isAllClear {
                Text(LocalizedStringKey(VerifyCopy.allClear), bundle: .module)
                    .scaledFont(.body)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
            }
            if Self.showsScopeNote(in: currentStateBlock) {
                Text(LocalizedStringKey(VerifyCopy.scopeNote), bundle: .module)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            }
        }
    }

    // MARK: - Findings

    private struct TableRow: Identifiable {
        let row: GuardianVerifyRow
        var id: String { row.relativePath }
    }

    private func findings(_ outcome: GuardianVerifyOutcome) -> some View {
        let visible = filter.apply(to: outcome.rows).map(TableRow.init)
        let selection = Binding<Set<String>>(
            get: { store.selectedPaths },
            set: { store.selectedPaths = Self.sanitizedSelection($0, rows: outcome.rows) }
        )
        return VStack(alignment: .leading, spacing: 10) {
            Picker(selection: $filter) {
                ForEach(Filter.allCases) { option in
                    Text(LocalizedStringKey(option.title), bundle: .module).tag(option)
                }
            } label: {
                Text(LocalizedStringKey(VerifyCopy.filterLabel), bundle: .module)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier(AccessibilityIdentifiers.Verify.filter)
            .onChange(of: filter) { _, _ in
                // A selection must never reach rows the user can no longer see.
                store.selectedPaths = []
            }

            Table(visible, selection: selection) {
                TableColumn(AppLocalization.string(VerifyCopy.fileColumn)) { item in
                    fileCell(item.row.relativePath)
                }
                .width(min: VerifyFindingsColumn.file.width.min, ideal: VerifyFindingsColumn.file.width.ideal)

                TableColumn(AppLocalization.string(VerifyCopy.statusColumn)) { item in
                    statusCell(item.row)
                }
                .width(min: VerifyFindingsColumn.status.width.min, ideal: VerifyFindingsColumn.status.width.ideal)

                TableColumn(AppLocalization.string(VerifyCopy.lastVerifiedColumn)) { item in
                    dateCell(item.row.lastVerifiedAt)
                }
                .width(
                    min: VerifyFindingsColumn.lastVerified.width.min,
                    ideal: VerifyFindingsColumn.lastVerified.width.ideal,
                    max: VerifyFindingsColumn.lastVerified.width.max
                )

                TableColumn(AppLocalization.string(VerifyCopy.changeFoundColumn)) { item in
                    dateCell(item.row.foundAt)
                }
                .width(
                    min: VerifyFindingsColumn.changeFound.width.min,
                    ideal: VerifyFindingsColumn.changeFound.width.ideal,
                    max: VerifyFindingsColumn.changeFound.width.max
                )
            }
            .frame(minHeight: 160)
            .accessibilityLabel(Text(LocalizedStringKey(VerifyCopy.findingsTableLabel), bundle: .module))
            .accessibilityIdentifier(AccessibilityIdentifiers.Verify.findingsTable)

            if outcome.summary.changed + outcome.summary.missing > 0 {
                Text(LocalizedStringKey(VerifyCopy.advice), bundle: .module)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// The name has its own line, so it never breaks inside the extension; the folder
    /// sits underneath. The tooltip and VoiceOver get the full path
    /// (chronoframe-planning#147).
    private func fileCell(_ path: String) -> some View {
        let lines = VerifyCopy.fileLines(path)
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: lines.name)
                .scaledFont(.body)
                .lineLimit(1)
                .truncationMode(.middle)
            if let folder = lines.folder {
                Text(verbatim: folder)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .help(path)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: path))
        // An ignored-children element has no role of its own; without one VoiceOver
        // cannot say what the cell is.
        .accessibilityAddTraits(.isStaticText)
    }

    /// The reason wraps instead of being cut off; the tooltip and VoiceOver get the
    /// whole status (chronoframe-planning#123).
    private func statusCell(_ row: GuardianVerifyRow) -> some View {
        let full = VerifyCopy.statusText(kind: row.kind, status: row.status)
        return VStack(alignment: .leading, spacing: 2) {
            Text(LocalizedStringKey(VerifyCopy.kindTitle(row.kind)), bundle: .module)
            if let detail = VerifyCopy.reason(kind: row.kind, status: row.status) {
                Text(verbatim: detail)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help(full)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: full))
        .accessibilityAddTraits(.isStaticText)
    }

    /// The date above the time, so the date columns can stay narrow.
    private func dateCell(_ date: Date?) -> some View {
        let full = VerifyCopy.dateText(date)
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(VerifyCopy.dateLines(date).enumerated()), id: \.offset) { _, line in
                Text(verbatim: line)
                    .scaledFont(.body)
                    .lineLimit(1)
            }
        }
        .help(full)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: full))
        .accessibilityAddTraits(.isStaticText)
    }

    // MARK: - Actions

    /// One line where it fits, otherwise two, so a long title is never cut off: in German
    /// the Start Tracking title doesn't fit beside the others in a small window.
    /// Not private, so a test can measure it.
    var actionRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                checkActions
                markExpectedAction
                Spacer(minLength: 0)
                exportAction
            }
            VStack(alignment: .leading, spacing: 8) {
                checkActionsLine
                HStack(spacing: 12) {
                    markExpectedAction
                    Spacer(minLength: 0)
                    exportAction
                }
            }
        }
    }

    /// The first line of the two-line layout, and the wider one.
    var checkActionsLine: some View {
        HStack(spacing: 12) { checkActions }
    }

    @ViewBuilder
    private var checkActions: some View {
        if store.phase == .checking {
            Button {
                store.cancel()
            } label: {
                Text(LocalizedStringKey(VerifyCopy.stopButton), bundle: .module)
            }
            .accessibilityIdentifier(AccessibilityIdentifiers.Verify.stop)
        } else {
            Button {
                Task { await appState.runVerify() }
            } label: {
                Text(LocalizedStringKey(VerifyCopy.checkNowButton), bundle: .module)
            }
            .disabled(store.phase != .idle)
            .accessibilityIdentifier(AccessibilityIdentifiers.Verify.checkNow)
        }

        if Self.offersStartTracking(canStartTracking: store.canStartTracking, phase: store.phase) {
            Button {
                store.confirmingTracking = true
            } label: {
                Text(LocalizedStringKey(VerifyCopy.startTrackingButton), bundle: .module)
            }
            .accessibilityIdentifier(AccessibilityIdentifiers.Verify.startTracking)
        }
    }

    private var markExpectedAction: some View {
        Button {
            store.confirmingMarkExpected = true
        } label: {
            Text(LocalizedStringKey(VerifyCopy.markExpectedButton), bundle: .module)
        }
        .disabled(store.phase != .idle || !store.canMarkExpected)
        .accessibilityIdentifier(AccessibilityIdentifiers.Verify.markExpected)
    }

    private var exportAction: some View {
        Button {
            appState.exportVerifyReport()
        } label: {
            Text(LocalizedStringKey(VerifyCopy.exportButton), bundle: .module)
        }
        .disabled(store.outcome == nil)
        .accessibilityIdentifier(AccessibilityIdentifiers.Verify.exportList)
    }

    // MARK: - Schedule

    private var scheduleBlock: some View {
        HStack(spacing: 12) {
            Toggle(isOn: $preferences.verifyAutoCheckEnabled) {
                Text(LocalizedStringKey(VerifyCopy.scheduleToggle), bundle: .module)
            }
            .accessibilityIdentifier(AccessibilityIdentifiers.Verify.scheduleToggle)

            Picker(selection: $preferences.verifyCheckIntervalSeconds) {
                Text(LocalizedStringKey(VerifyCopy.everyWeek), bundle: .module).tag(604_800)
                Text(LocalizedStringKey(VerifyCopy.everyMonth), bundle: .module).tag(2_592_000)
            } label: {
                Text(LocalizedStringKey(VerifyCopy.scheduleIntervalLabel), bundle: .module)
            }
            .labelsHidden()
            .fixedSize()
            .disabled(!preferences.verifyAutoCheckEnabled)
            .accessibilityIdentifier(AccessibilityIdentifiers.Verify.intervalPicker)

            if preferences.verifyAutoCheckEnabled, let next = store.scheduleState.nextRunAt {
                Text(verbatim: VerifyCopy.nextCheck(VerifyCopy.dateText(next)))
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            }
        }
    }
}

/// The widths of the findings table's columns. File and Status take the room; the
/// dates sit on two lines so their columns can stay narrow. The table doesn't shrink a
/// column below its ideal width, so the ideals have to fit the narrowest window
/// (chronoframe-planning#123).
enum VerifyFindingsColumn: CaseIterable {
    case file, status, lastVerified, changeFound

    var width: (min: CGFloat, ideal: CGFloat, max: CGFloat?) {
        switch self {
        case .file: return (min: 100, ideal: 156, max: nil)
        case .status: return (min: 180, ideal: 180, max: nil)
        case .lastVerified: return (min: 96, ideal: 96, max: 220)
        case .changeFound: return (min: 96, ideal: 96, max: 220)
        }
    }
}
