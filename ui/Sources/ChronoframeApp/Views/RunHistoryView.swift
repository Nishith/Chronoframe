#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import SwiftUI

enum HistoryFilter: String, CaseIterable, Identifiable {
    case all
    case reports
    case receipts
    case logs
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:
            return String(localized: "All", bundle: .module)
        case .reports:
            return String(localized: "Reports", bundle: .module)
        case .receipts:
            return String(localized: "Receipts", bundle: .module)
        case .logs:
            return String(localized: "Logs", bundle: .module)
        case .other:
            return String(localized: "Other", bundle: .module)
        }
    }

    func matches(_ entry: RunHistoryEntry) -> Bool {
        switch self {
        case .all:
            return true
        case .reports:
            return entry.kind == .dryRunReport || entry.kind == .csvArtifact || entry.kind == .runOutcome
        case .receipts:
            return entry.kind == .auditReceipt
                || entry.kind == .dedupeAuditReceipt
                || entry.kind == .reorganizeAuditReceipt
                || entry.kind == .jsonArtifact
        case .logs:
            return entry.kind == .runLog || entry.kind == .queueDatabase
        case .other:
            return !(matchesCategory(.reports, entry) || matchesCategory(.receipts, entry) || matchesCategory(.logs, entry))
        }
    }

    private func matchesCategory(_ category: HistoryFilter, _ entry: RunHistoryEntry) -> Bool {
        switch category {
        case .all, .other:
            return false
        case .reports:
            return entry.kind == .dryRunReport || entry.kind == .csvArtifact || entry.kind == .runOutcome
        case .receipts:
            return entry.kind == .auditReceipt
                || entry.kind == .dedupeAuditReceipt
                || entry.kind == .reorganizeAuditReceipt
                || entry.kind == .jsonArtifact
        case .logs:
            return entry.kind == .runLog || entry.kind == .queueDatabase
        }
    }
}

/// History's two modes (FAA C-11): today's reports and logs, and Find a Photo.
enum HistoryViewMode: String, CaseIterable, Identifiable {
    case reportsAndLogs
    case findAPhoto

    var id: String { rawValue }

    var title: String {
        switch self {
        case .reportsAndLogs:
            return String(localized: "Reports and Logs", bundle: .module)
        case .findAPhoto:
            return String(localized: "Find a Photo", bundle: .module)
        }
    }
}

private struct HistorySection: Identifiable {
    // Identify by `date` rather than a fresh UUID per instance, so that
    // when `groupedEntries` rebuilds (a search-text change, a filter
    // flip, a store refresh) SwiftUI sees the same identity for an
    // unchanged section and preserves animation/scroll/hover state.
    var id: Date { date }
    let date: Date
    let entries: [RunHistoryEntry]
}

struct RunHistoryView: View {
    let appState: AppState
    @ObservedObject private var historyStore: HistoryStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchText = ""
    @State private var viewMode: HistoryViewMode = .reportsAndLogs
    /// The name typed in Find a Photo. The one search field edits this or
    /// `searchText`, depending on the mode; it is mirrored into the lookup
    /// store's query, which MediaLookupView debounces into a search.
    @State private var findText = ""
    @State private var historyFilter: HistoryFilter = .all
    @State private var pendingRevertEntry: RunHistoryEntry?
    @State private var selectedReceiptEntry: RunHistoryEntry?
    @State private var selectedOutcomeEntry: RunHistoryEntry?
    @State private var selectedTimelineMonth: String? = nil
    @State private var isTimelineScrubbing = false
    @State private var isReconnecting = false

    private static let fileSizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter
    }()

    init(appState: AppState) {
        self.appState = appState
        self._historyStore = ObservedObject(wrappedValue: appState.historyStore)
    }

    var body: some View {
        VStack(spacing: 0) {
            modePicker

            switch viewMode {
            case .reportsAndLogs:
                reportsAndLogsContent
            case .findAPhoto:
                MediaLookupView(
                    store: appState.mediaLookupStore,
                    historyEntries: historyStore.entries,
                    historyDestinationRoot: historyStore.destinationRoot,
                    onOpenReceipt: { selectedReceiptEntry = $0 }
                )
            }
        }
        .darkroom()
        .navigationTitle("History")
        .searchable(text: searchFieldText, prompt: Text(Self.searchPrompt(for: viewMode)))
        .onChange(of: findText) { _, newValue in
            appState.mediaLookupStore.query.nameContains = newValue
        }
        .confirmationDialog(
            Self.confirmationTitle(for: pendingRevertEntry),
            isPresented: Binding(
                get: { pendingRevertEntry != nil },
                set: { if !$0 { pendingRevertEntry = nil } }
            ),
            presenting: pendingRevertEntry
        ) { entry in
            Button(Self.confirmationActionLabel(for: entry), role: Self.confirmationActionRole(for: entry)) {
                appState.revertHistoryEntry(entry)
                pendingRevertEntry = nil
            }
            Button("Cancel", role: .cancel) {
                pendingRevertEntry = nil
            }
        } message: { entry in
            Text(Self.confirmationMessage(for: entry))
        }
        .sheet(item: $selectedReceiptEntry) { entry in
            ReceiptDetailSheet(entry: entry, appState: appState)
        }
        .sheet(item: $selectedOutcomeEntry) { entry in
            RunOutcomeDetailSheet(appState: appState, recordPath: entry.path, accountingLine: nil, metrics: nil)
        }
    }

    private var reportsAndLogsContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Layout.sectionSpacing) {
                headerStrip

                if !heroStripIsEmpty {
                    heroStrip
                }

                if let error = historyStore.lastRefreshError, !error.isEmpty {
                    refreshErrorStrip(error)
                }

                reusableSourcesSection
                    .disabled(historyUnavailable)
                recoveryCenterSection
                    .disabled(historyUnavailable)
                archiveSection
                    .disabled(historyUnavailable)
            }
            .padding(DesignTokens.Layout.contentPadding)
            .frame(maxWidth: DesignTokens.Layout.archiveMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var modePicker: some View {
        Picker("History view", selection: $viewMode) {
            ForEach(HistoryViewMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 360)
        .padding(.horizontal, DesignTokens.Layout.contentPadding)
        .padding(.top, DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityLabel("History view")
        .accessibilityIdentifier(AccessibilityIdentifiers.historyMode)
    }

    private var searchFieldText: Binding<String> {
        switch viewMode {
        case .reportsAndLogs:
            return $searchText
        case .findAPhoto:
            return $findText
        }
    }

    /// The one search field's prompt: it filters reports and logs, or names the
    /// original file to find.
    static func searchPrompt(for mode: HistoryViewMode) -> String {
        switch mode {
        case .reportsAndLogs:
            return String(localized: "Search reports and logs", bundle: .module)
        case .findAPhoto:
            return String(localized: "Original file name, for example IMG_1234", bundle: .module)
        }
    }

    // MARK: - Confirmation copy

    /// Dedupe revert restores files from the Trash; the prior single
    /// hardcoded message used transfer-revert language ("remove the
    /// files this receipt copied, but only if their contents still
    /// match…") which was wrong for dedupe receipts. Branch by
    /// `entry.kind` so the dialog matches the actual operation. The
    /// helpers are static + pure so they can be tested without
    /// rendering SwiftUI.
    static func confirmationTitle(for entry: RunHistoryEntry?) -> String {
        switch entry?.kind {
        case .dedupeAuditReceipt: return String(localized: "Restore deduplicated files?", bundle: .module)
        case .reorganizeAuditReceipt: return String(localized: "Undo this reorganize?", bundle: .module)
        default: return String(localized: "Undo this copy?", bundle: .module)
        }
    }

    static func confirmationActionLabel(for entry: RunHistoryEntry) -> String {
        switch entry.kind {
        case .dedupeAuditReceipt: return String(localized: "Restore", bundle: .module)
        case .reorganizeAuditReceipt: return String(localized: "Undo", bundle: .module)
        default: return String(localized: "Undo", bundle: .module)
        }
    }

    static func confirmationActionRole(for entry: RunHistoryEntry) -> ButtonRole? {
        switch entry.kind {
        case .dedupeAuditReceipt, .reorganizeAuditReceipt: return nil
        default: return .destructive
        }
    }

    static func confirmationMessage(for entry: RunHistoryEntry) -> String {
        switch entry.kind {
        case .dedupeAuditReceipt:
            return String(localized: "Chronoframe will move the files that duplicate cleanup sent to the Trash back to their original locations. Files that have since been emptied from the Trash cannot be restored.\n\nReceipt: \(entry.relativePath)", bundle: .module)
        case .reorganizeAuditReceipt:
            return String(localized: "Chronoframe will move the files this reorganize changed back to their previous locations, but only if their contents still match the receipt.\n\nReceipt: \(entry.relativePath)", bundle: .module)
        default:
            return String(localized: "Chronoframe will remove the files this receipt copied, but only if their contents still match the original copy. Files modified after the original copy will be preserved.\n\nReceipt: \(entry.relativePath)", bundle: .module)
        }
    }

    // MARK: - Header strip

    private var headerStrip: some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Archive")
                    .scaledFont(.title)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)

                Text(headerMessage)
                    .scaledFont(.subtitle)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                    .lineLimit(2)
                    .padding(.horizontal, 2)
                    .background(DesignTokens.ColorSystem.canvas)
            }

            Spacer(minLength: DesignTokens.Spacing.md)

            Button {
                appState.openDestination()
            } label: {
                Label("Open Destination", systemImage: "folder")
            }
            .buttonStyle(.bordered)
            .disabled(historyStore.destinationRoot.isEmpty)
        }
    }

    private var headerMessage: String {
        if historyUnavailable {
            return historyStore.entries.isEmpty
                ? String(localized: "History could not be loaded.", bundle: .module)
                : String(localized: "Access unavailable. Previously loaded entries may be out of date.", bundle: .module)
        }
        if historyStore.entries.isEmpty {
            return historyStore.destinationRoot.isEmpty
                ? String(localized: "Choose a destination in Organize › Choose Folders, then a preview will create the first report here.", bundle: .module)
                : String(localized: "Start a preview or copy to build the first entries in this archive.", bundle: .module)
        }
        return PluralPhrases.historySummary(reports: historyStore.entries.count, folders: historyStore.reusableSources.count)
    }

    // MARK: - Hero strip (P1.3)

    /// Returns true when there isn't enough archive data to render a meaningful
    /// hero strip — e.g. no completed transfers yet. Keeps the empty
    /// destination state quiet rather than showing "0 frames archived".
    private var heroStripIsEmpty: Bool {
        !Self.shouldShowArchiveOverview(receiptEntries: archiveOverviewReceiptEntries, totalFramesArchived: totalFramesArchived)
    }

    private var heroStrip: some View {
        DarkroomPanel(variant: .panel) {
            HStack(alignment: .center, spacing: DesignTokens.Spacing.lg) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(totalFramesArchived.formatted())
                        .scaledFont(.display)
                        .monospacedDigit()
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                        .contentTransition(.numericText())

                    Text("frames archived")
                        .scaledFont(.label)
                        .tracking(0.8)
                        .textCase(.uppercase)
                        .foregroundStyle(DesignTokens.ColorSystem.captionText)

                    Text(sinceLabel)
                        .scaledFont(.body)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                }
                .frame(maxWidth: 220, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(PluralPhrases.archiveOverview(frames: totalFramesArchived, copies: archiveOverviewReceiptEntries.count))

                Divider()
                    .frame(height: 120)

                InteractiveTimelineView(
                    buckets: timelineBuckets,
                    barFills: barFills,
                    selectedBucketKey: $selectedTimelineMonth,
                    isScrubbing: $isTimelineScrubbing,
                    customAccessibilityValue: timelineAccessibilityValue
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var totalFramesArchived: Int {
        historyStore.transferredSources.reduce(0) { $0 + $1.totalCopiedCount }
    }

    private var sinceLabel: String {
        guard let earliest = archiveOverviewReceiptEntries.last?.createdAt else {
            return "—"
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        return String(localized: "Since \(formatter.string(from: earliest)) · \(archiveOverviewReceiptEntries.count) \(archiveOverviewReceiptEntries.count == 1 ? String(localized: "copy", bundle: .module) : String(localized: "copies", bundle: .module))", bundle: .module)
    }

    private var archiveOverviewReceiptEntries: [RunHistoryEntry] {
        Self.archiveOverviewReceiptEntries(from: historyStore.entries)
    }

    static func archiveOverviewReceiptEntries(from entries: [RunHistoryEntry]) -> [RunHistoryEntry] {
        entries
            .filter { $0.kind == .auditReceipt }
            .sorted { $0.createdAt > $1.createdAt }
    }

    static func shouldShowArchiveOverview(receiptEntries: [RunHistoryEntry], totalFramesArchived: Int) -> Bool {
        !receiptEntries.isEmpty && totalFramesArchived > 0
    }

    private var timelineBuckets: [DateHistogramBucket] {
        Self.makeTimelineBuckets(from: archiveOverviewReceiptEntries)
    }

    static func makeTimelineBuckets(from receiptEntries: [RunHistoryEntry]) -> [DateHistogramBucket] {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone.current

        let grouped = Dictionary(grouping: receiptEntries) { entry in
            formatter.string(from: entry.createdAt)
        }

        return grouped.map { key, entries in
            DateHistogramBucket(key: key, plannedCount: entries.count)
        }.sorted { $0.key < $1.key }
    }

    private var barFills: [Double] {
        Array(repeating: 1.0, count: timelineBuckets.count)
    }

    private var timelineAccessibilityValue: String {
        if let key = selectedTimelineMonth {
            let matchingBucket = timelineBuckets.first { $0.key == key }
            let count = matchingBucket?.plannedCount ?? 0
            return PluralPhrases.timelineSelectedValue(month: formatMonthYear(key), countPhrase: PluralPhrases.copies(count), monthCount: timelineBuckets.count)
        }
        let total = timelineBuckets.reduce(0) { $0 + $1.plannedCount }
        return PluralPhrases.timelineUnselectedValue(countPhrase: PluralPhrases.copies(total), monthCount: timelineBuckets.count)
    }

    private func formatMonthYear(_ key: String) -> String {
        guard key != "Unknown", key.count >= 7 else {
            return key == "Unknown" ? String(localized: "Unknown Date", bundle: .module) : key
        }
        let yearPart = key.prefix(4)
        let monthPart = key.dropFirst(5).prefix(2)
        guard let month = Int(monthPart), (1...12).contains(month) else {
            return key
        }
        let monthName = DateFormatter().monthSymbols[month - 1]
        return "\(monthName) \(yearPart)"
    }

    /// Looks the sentence up as a `%@` template and fills the folder name in
    /// afterwards, so it is translated whatever the folder is called.
    static func reconnectBody(folderName: String, bundle: Bundle = .module) -> String {
        AppLocalization.format(
            "Chronoframe can’t currently access “%@”. Choose this same folder again to restore access and load History. Reconnecting does not change your media files.",
            folderName,
            bundle: bundle
        )
    }

    private func refreshErrorStrip(_ message: String) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(DesignTokens.ColorSystem.statusWarning)
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                Text(LocalizedStringKey(historyStore.needsFolderAccess ? "Reconnect your archive folder" : "History unavailable"), bundle: .module)
                    .font(.headline)
                Text(historyStore.needsFolderAccess
                     ? Self.reconnectBody(folderName: URL(fileURLWithPath: historyStore.destinationRoot).lastPathComponent)
                     : message)
                Text(historyStore.destinationRoot)
                    .font(.caption)
                    .textSelection(.enabled)
                if let error = historyStore.reconnectError {
                    Text(error).foregroundStyle(DesignTokens.ColorSystem.statusWarning)
                }
                if historyStore.needsFolderAccess {
                    Button(isReconnecting ? "Reconnecting…" : "Choose Folder…") {
                        isReconnecting = true
                        Task { @MainActor in
                            defer { isReconnecting = false }
                            await appState.reconnectHistoryFolder()
                        }
                    }
                    .disabled(isReconnecting)
                } else {
                    Button("Retry") {
                        Task { await historyStore.loadEntries() }
                    }
                }
            }
            .scaledFont(.body)
            .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
        }
        .padding(DesignTokens.Layout.compactPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Corner.innerCard, style: .continuous)
                .fill(DesignTokens.ColorSystem.statusWarning.opacity(0.08))
        )
    }

    // MARK: - Recovery center

    private var historyUnavailable: Bool { historyStore.lastRefreshError != nil }

    private var unavailableHistoryState: some View {
        EmptyStateView(
            title: "History Unavailable",
            message: historyStore.needsFolderAccess
                ? "History is unavailable until folder access is restored. Use Choose Folder above to reconnect your archive."
                : "History could not be loaded. Check the message above before trying again.",
            systemImage: "folder.badge.questionmark"
        )
    }

    private var recoveryCenterSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            SectionHeading(
                title: "Undo Center",
                message: "Recent copies, duplicate cleanups, and reorganizes that have a recovery receipt."
            )

            let receipts = filteredRecoveryReceipts
            if receipts.isEmpty {
                if historyUnavailable {
                    unavailableHistoryState
                } else {
                    EmptyStateView(
                        title: "Nothing to Undo Yet",
                        message: "Copies, duplicate cleanups, and reorganizes write receipts here when they can be undone safely.",
                        systemImage: "arrow.uturn.backward.circle"
                    )
                }
            } else {
                DarkroomPanel(variant: .panel) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(receipts.prefix(5).enumerated()), id: \.element.id) { index, entry in
                            if index != 0 {
                                Rectangle()
                                    .fill(DesignTokens.ColorSystem.hairline.opacity(0.5))
                                    .frame(height: 0.5)
                            }
                            recoveryRow(for: entry)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier(AccessibilityIdentifiers.recoveryCenterSection)
    }

    private var filteredRecoveryReceipts: [RunHistoryEntry] {
        historyStore.entries
            .filter {
                $0.kind == .auditReceipt
                    || $0.kind == .dedupeAuditReceipt
                    || $0.kind == .reorganizeAuditReceipt
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private func recoveryRow(for entry: RunHistoryEntry) -> some View {
        HStack(alignment: .center, spacing: DesignTokens.Spacing.md) {
            Image(systemName: recoverySymbol(for: entry.kind))
                .foregroundStyle(tint(for: entry.kind))
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 3) {
                Text(Self.recoveryTitle(for: entry))
                    .font(.subheadline.weight(.semibold))
                Text("\(entry.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(entry.relativePath)")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: DesignTokens.Spacing.md)

            if Self.offersUndo(for: entry) {
                Button(Self.confirmationActionLabel(for: entry)) {
                    pendingRevertEntry = entry
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, DesignTokens.Spacing.sm)
    }

    private func recoverySymbol(for kind: RunHistoryEntryKind) -> String {
        switch kind {
        case .dedupeAuditReceipt:
            return "trash.slash"
        case .reorganizeAuditReceipt:
            return "rectangle.3.offgrid"
        default:
            return "arrow.uturn.backward.circle"
        }
    }

    /// A cleanup whose files are all back has nothing left to undo.
    static func offersUndo(for entry: RunHistoryEntry) -> Bool {
        entry.restoredAt == nil
    }

    static func recoveryTitle(for entry: RunHistoryEntry) -> String {
        switch entry.kind {
        case .dedupeAuditReceipt where entry.restoredAt != nil:
            return String(localized: "Duplicate cleanup was restored", bundle: .module)
        case .dedupeAuditReceipt:
            return String(localized: "Duplicate cleanup can be restored", bundle: .module)
        case .reorganizeAuditReceipt:
            return String(localized: "Reorganize can be undone", bundle: .module)
        default:
            return String(localized: "Copy can be undone", bundle: .module)
        }
    }

    // MARK: - Reusable sources

    private var reusableSourcesSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            SectionHeading(
                title: "Reusable Folders",
                message: "Folders from completed copies into this destination."
            )

            if historyStore.reusableSources.isEmpty {
                if historyUnavailable {
                    unavailableHistoryState
                } else {
                    EmptyStateView(
                        title: "No Reusable Folders Yet",
                        message: "After a completed copy, the folder will appear here so you can use it again without re-entering the path.",
                        systemImage: "folder.badge.questionmark"
                    )
                }
            } else {
                DarkroomPanel(variant: .panel) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(historyStore.reusableSources.enumerated()), id: \.element.id) { index, record in
                            if index != 0 {
                                Rectangle()
                                    .fill(DesignTokens.ColorSystem.hairline)
                                    .frame(height: 0.5)
                            }
                            transferredSourceRow(for: record)
                        }
                    }
                }
            }
        }
    }

    static func sourceFolderLabel(for sourcePath: String) -> String {
        URL(fileURLWithPath: sourcePath).lastPathComponent
    }

    private func transferredSourceRow(for record: TransferredSourceRecord) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.md) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.sourceFolderLabel(for: record.sourcePath))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                    .lineLimit(1)
                Text(record.sourcePath)
                    .scaledFont(.mono)
                    .foregroundStyle(DesignTokens.ColorSystem.captionText)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: DesignTokens.Spacing.sm) {
                    Text("Last used \(record.lastTransferredAt.formatted(date: .abbreviated, time: .shortened))")
                    Circle()
                        .fill(DesignTokens.ColorSystem.separatorText)
                        .frame(width: 3, height: 3)
                        .accessibilityHidden(true)
                    Text("\(record.runCount) \(record.runCount == 1 ? String(localized: "copy", bundle: .module) : String(localized: "copies", bundle: .module))")
                    Circle()
                        .fill(DesignTokens.ColorSystem.separatorText)
                        .frame(width: 3, height: 3)
                        .accessibilityHidden(true)
                    Text("\(record.totalCopiedCount) copied")
                }
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.metadataText)
            }

            Spacer(minLength: DesignTokens.Spacing.md)

            Button("Use Again") {
                Task { await appState.useHistoricalSource(record) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier(AccessibilityIdentifiers.useHistoricalSourceButton)

            Menu {
                Button("Reveal in Finder") {
                    appState.revealTransferredSource(record)
                }
                .accessibilityIdentifier(AccessibilityIdentifiers.revealHistoricalSourceButton)
                Divider()
                Button("Forget This Folder", role: .destructive) {
                    appState.forgetTransferredSource(record)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DesignTokens.ColorSystem.captionText)
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityActionsMenu(
                label: "Actions for folder",
                hint: "Reveal this folder in Finder or forget it."
            )
        }
        .padding(.horizontal, 2)
        .padding(.vertical, DesignTokens.Spacing.sm)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Archive (artifact list)

    private var archiveSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.md) {
                SectionHeading(
                    title: "Reports and Logs",
                    message: "Reports, receipts, and logs from every preview and copy."
                )

                Spacer(minLength: DesignTokens.Spacing.md)

                if selectedTimelineMonth != nil {
                    Button(action: {
                        Motion.withMotion(Motion.mechanical, reduceMotion: reduceMotion) {
                            selectedTimelineMonth = nil
                        }
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "xmark.circle.fill")
                            Text("Clear Timeline Filter")
                        }
                        .scaledFont(.label)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
                    .accessibilityIdentifier("ClearTimelineFilterButton")
                }

                Picker("Filter", selection: $historyFilter) {
                    ForEach(HistoryFilter.allCases) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                // German segment titles ("Protokolle", "Sonstige") need more
                // room than English; at 320 the last segment clipped.
                .frame(maxWidth: 440)
                .accessibilityLabel("Filter reports and logs")
                .accessibilityIdentifier(AccessibilityIdentifiers.historyFilterControl)
            }

            if filteredEntries.isEmpty {
                if historyUnavailable {
                    unavailableHistoryState
                } else {
                    EmptyStateView(
                        title: historyStore.entries.isEmpty ? "No Reports or Logs Yet" : "No Matching Reports or Logs",
                        message: historyStore.entries.isEmpty
                            ? "Start a preview or copy, then return here to inspect reports, receipts, and logs."
                            : (selectedTimelineMonth != nil ? "Try a different filter, search term, or clear the timeline filter." : "Try a different filter or search term."),
                        systemImage: "doc.text.magnifyingglass"
                    )
                }
            } else {
                DarkroomPanel(variant: .panel) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(groupedEntries.enumerated()), id: \.element.id) { sectionIndex, section in
                            if sectionIndex != 0 {
                                Rectangle()
                                    .fill(DesignTokens.ColorSystem.hairline)
                                    .frame(height: 0.5)
                                    .padding(.vertical, DesignTokens.Spacing.sm)
                            }

                            VStack(alignment: .leading, spacing: 0) {
                                sectionHeader(for: section.date)

                                ForEach(Array(section.entries.enumerated()), id: \.element.id) { entryIndex, entry in
                                    if entryIndex != 0 {
                                        Rectangle()
                                            .fill(DesignTokens.ColorSystem.hairline.opacity(0.5))
                                            .frame(height: 0.5)
                                    }
                                    artifactRow(for: entry)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func sectionHeader(for date: Date) -> some View {
        Text(date.formatted(date: .abbreviated, time: .omitted).uppercased())
            .scaledFont(.label)
            .foregroundStyle(DesignTokens.ColorSystem.captionText)
            .tracking(0.8)
            .padding(.bottom, DesignTokens.Spacing.xs)
            .padding(.top, DesignTokens.Spacing.xs)
    }

    private func artifactRow(for entry: RunHistoryEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.sm) {
            Circle()
                .fill(ribbonTint(for: entry.kind))
                .frame(width: 6, height: 6)
                .padding(.top, 4)
                .accessibilityHidden(true)

            Image(systemName: entry.kind.systemImage)
                .font(.system(size: 14))
                .foregroundStyle(tint(for: entry.kind))
                .frame(width: 20, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: Self.rowTitle(for: entry))
                    .scaledFont(.body)
                    .fontWeight(.medium)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let badge = RecoveryBadgeFormatter.title(for: entry.recoveryState) {
                    Text(LocalizedStringKey(badge), bundle: .module)
                        .scaledFont(.label)
                        .fontWeight(.semibold)
                        .foregroundStyle(DesignTokens.ColorSystem.statusWarning)
                }

                HStack(spacing: DesignTokens.Spacing.sm) {
                    Text(LocalizedStringKey(entry.kind.title), bundle: .module)
                    Circle()
                        .fill(DesignTokens.ColorSystem.separatorText)
                        .frame(width: 3, height: 3)
                        .accessibilityHidden(true)
                    Text(entry.createdAt.formatted(date: .omitted, time: .shortened))
                    if let size = entry.fileSizeBytes {
                        Circle()
                            .fill(DesignTokens.ColorSystem.separatorText)
                            .frame(width: 3, height: 3)
                            .accessibilityHidden(true)
                        Text(Self.fileSizeFormatter.string(fromByteCount: size))
                    }
                }
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.captionText)
            }

            Spacer(minLength: DesignTokens.Spacing.sm)

            Text(entry.relativePath)
                .scaledFont(.mono)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 260, alignment: .trailing)

            Button("Open") {
                if entry.kind == .auditReceipt || entry.kind == .dedupeAuditReceipt || entry.kind == .reorganizeAuditReceipt {
                    selectedReceiptEntry = entry
                } else if entry.kind == .runOutcome {
                    selectedOutcomeEntry = entry
                } else {
                    appState.openHistoryEntry(entry)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel(Text(verbatim: Self.openAccessibilityLabel(for: entry)))
            .accessibilityIdentifier(AccessibilityIdentifiers.openArtifact(entry.id))

            Menu {
                Button("Reveal in Finder") {
                    appState.revealHistoryEntry(entry)
                }
                .accessibilityIdentifier(AccessibilityIdentifiers.revealArtifact(entry.id))
                Button("Copy Path") {
                    PathClipboard.copy(entry.path, to: SystemPathPasteboard.shared)
                }
                .accessibilityIdentifier(AccessibilityIdentifiers.copyArtifactPath(entry.id))
                ShareLink(item: RunArtifactShare.fileURL(for: entry)) {
                    Text("Share…")
                }
                if Self.offersUndo(for: entry),
                   entry.kind == .auditReceipt || entry.kind == .dedupeAuditReceipt || entry.kind == .reorganizeAuditReceipt {
                    Divider()
                    Button("Undo…") {
                        pendingRevertEntry = entry
                    }
                    .accessibilityIdentifier(AccessibilityIdentifiers.revertArtifact(entry.id))
                }
                Divider()
                Button("Move to Trash", role: .destructive) {
                    historyStore.remove(entry: entry)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DesignTokens.ColorSystem.captionText)
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityActionsMenu(
                labelTemplate: "Actions for %@",
                subject: Self.rowTitle(for: entry),
                hint: "Reveal, undo, or move this file to Trash."
            )
        }
        .padding(.vertical, DesignTokens.Spacing.sm)
        .accessibilityElement(children: .contain)
    }

    private var filteredEntries: [RunHistoryEntry] {
        Self.filterEntries(
            historyStore.entries,
            filter: historyFilter,
            searchText: searchText,
            selectedTimelineMonth: selectedTimelineMonth
        )
    }

    /// The name a History row shows. The fixed kinds use the translated kind
    /// title (`entry.title` is English); CSV and JSON files keep the title
    /// made from their file name.
    static func rowTitle(for entry: RunHistoryEntry, bundle: Bundle = AppLocalization.resourceBundle) -> String {
        switch entry.kind {
        case .csvArtifact, .jsonArtifact:
            return entry.title
        case .dryRunReport, .auditReceipt, .dedupeAuditReceipt, .reorganizeAuditReceipt, .runLog, .queueDatabase, .runOutcome:
            return AppLocalization.string(entry.kind.title, bundle: bundle)
        }
    }

    static func openAccessibilityLabel(for entry: RunHistoryEntry, bundle: Bundle = AppLocalization.resourceBundle) -> String {
        AppLocalization.format("Open %@", rowTitle(for: entry, bundle: bundle), bundle: bundle)
    }

    static func filterEntries(
        _ entries: [RunHistoryEntry],
        filter: HistoryFilter,
        searchText: String,
        selectedTimelineMonth: String?,
        bundle: Bundle = AppLocalization.resourceBundle
    ) -> [RunHistoryEntry] {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone.current

        return entries
            .filter { filter.matches($0) }
            .filter { entry in
                guard !searchText.isEmpty else { return true }
                let query = searchText.lowercased()
                return entry.title.lowercased().contains(query)
                    || entry.relativePath.lowercased().contains(query)
                    || entry.kind.title.lowercased().contains(query)
                    || AppLocalization.string(entry.kind.title, bundle: bundle).lowercased().contains(query)
            }
            .filter { entry in
                guard let monthFilter = selectedTimelineMonth else { return true }
                return formatter.string(from: entry.createdAt) == monthFilter
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private var groupedEntries: [HistorySection] {
        let grouped = Dictionary(grouping: filteredEntries) { entry in
            Calendar.current.startOfDay(for: entry.createdAt)
        }

        return grouped
            .keys
            .sorted(by: >)
            .map { date in
                HistorySection(
                    date: date,
                    entries: grouped[date]?.sorted(by: { $0.createdAt > $1.createdAt }) ?? []
                )
            }
    }

    private func tint(for kind: RunHistoryEntryKind) -> SwiftUI.Color {
        switch kind {
        case .dryRunReport, .csvArtifact:
            return DesignTokens.ColorSystem.accentAction
        case .auditReceipt, .jsonArtifact, .runOutcome:
            return DesignTokens.ColorSystem.statusSuccess
        case .dedupeAuditReceipt, .reorganizeAuditReceipt:
            return DesignTokens.ColorSystem.accentWaypoint
        case .runLog:
            return DesignTokens.ColorSystem.accentWaypoint
        case .queueDatabase:
            return DesignTokens.ColorSystem.statusActive
        }
    }

    /// Status-tinted dot for the artifact ribbon. Green for completed
    /// transfers/dedupe/reorganize that wrote a receipt; amber for in-flight
    /// or partial states (previews, logs); muted for everything else.
    private func ribbonTint(for kind: RunHistoryEntryKind) -> SwiftUI.Color {
        switch kind {
        case .auditReceipt, .dedupeAuditReceipt, .reorganizeAuditReceipt:
            return DesignTokens.ColorSystem.statusSuccess
        case .dryRunReport, .csvArtifact, .jsonArtifact, .runOutcome:
            return DesignTokens.ColorSystem.accentAction
        case .runLog, .queueDatabase:
            return DesignTokens.ColorSystem.inkMuted
        }
    }
}

struct ReceiptDetailSheet: View {
    let entry: RunHistoryEntry
    let appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var transfers: [ReceiptVisualItem] = []
    @State private var metadata: ReceiptMetadata? = nil
    @State private var verificationResults: [String: VerificationStatus] = [:]
    @State private var isVerifying = false
    @State private var errorMessage: String? = nil
    @State private var receiptSecurityScope: SecurityScopedFolderAccess?
    private var receiptDestinationRoot: String {
        URL(fileURLWithPath: entry.path).deletingLastPathComponent().deletingLastPathComponent().path
    }
    /// Finding #9: an explicit decode-completed flag. `transfers.isEmpty` was
    /// used as the loading signal, so a valid receipt with zero items showed an
    /// endless "Loading…" spinner. Tracking load completion separately lets a
    /// genuinely empty receipt render its own empty state.
    @State private var hasLoaded = false
    @State private var showingRevertConfirmation = false

    enum VerificationStatus: String, Sendable {
        case pending = "Pending"
        case matching = "Match"
        case mismatch = "Modified"
        case missing = "Missing"
        /// The drive or folder could not be reached, so the file was not checked.
        case unavailable = "Unavailable"
    }

    struct ReceiptVisualItem: Identifiable, Sendable {
        let id = UUID()
        let source: String
        let dest: String
        let hash: String
        let sizeBytes: Int64?
    }

    struct ReceiptMetadata: Sendable {
        let title: String
        let timestamp: Date
        let status: String
        let schemaVersion: Int
        let totalFiles: Int
        let bytesReclaimed: Int64?
        let recoveryState: MutationRecoveryState?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Layout.sectionSpacing) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(LocalizedStringKey(metadata?.title ?? entry.kind.title), bundle: .module)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                    if let meta = metadata {
                        Text("Date: \(meta.timestamp.formatted(date: .abbreviated, time: .shortened)) · Status: \(AppLocalization.string(meta.status))")
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                        Text(verbatim: PluralPhrases.files(meta.totalFiles))
                            .font(.caption)
                            .accessibilityIdentifier(AccessibilityIdentifiers.receiptFileCount)
                        if let badge = RecoveryBadgeFormatter.title(for: meta.recoveryState) {
                            Text(LocalizedStringKey(badge), bundle: .module)
                                .scaledFont(.label)
                                .fontWeight(.semibold)
                                .foregroundStyle(DesignTokens.ColorSystem.statusWarning)
                        }
                    }
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(DesignTokens.ColorSystem.captionText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close receipt")
                .accessibilityIdentifier(AccessibilityIdentifiers.receiptCloseButton)
            }

            if let error = errorMessage {
                Text(error)
                    .foregroundStyle(DesignTokens.ColorSystem.statusWarning)
                    .padding()
            } else if !hasLoaded {
                VStack {
                    ProgressView("Loading receipt content...")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if transfers.isEmpty {
                VStack {
                    Text("This receipt has no recorded items.")
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Build only visible rows; a 10,000-file receipt must not
                // instantiate thousands of text/layout/context-menu trees.
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(transfers) { item in
                            HStack(alignment: .center) {
                                Image(systemName: isVideo(item.dest) ? "video" : "photo")
                                    .foregroundStyle(DesignTokens.ColorSystem.captionText)
                                    .frame(width: 20)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(URL(fileURLWithPath: item.dest).lastPathComponent)
                                        .font(.subheadline.weight(.medium))
                                    Text(item.dest)
                                        .font(.caption2)
                                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }

                                Spacer()

                                if let size = item.sizeBytes {
                                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                        .font(.caption)
                                        .foregroundStyle(DesignTokens.ColorSystem.captionText)
                                }

                                statusView(for: item.dest)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(DesignTokens.ColorSystem.hairline.opacity(0.15))
                            )
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("receiptRow-\(item.id)")
                            .contextMenu {
                                Button("Reveal in Finder") {
                                    NSWorkspace.shared.selectFile(item.dest, inFileViewerRootedAtPath: "")
                                }
                            }
                        }
                    }
                }
                .frame(height: 400)
                .accessibilityIdentifier(AccessibilityIdentifiers.receiptItemList)

                // Actions Footer
                HStack {
                    Button(isVerifying ? "Verifying..." : "Verify Status") {
                        Task { await runVerification() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isVerifying)
                    .accessibilityIdentifier(AccessibilityIdentifiers.receiptVerifyButton)

                    Spacer()

                    if RunHistoryView.offersUndo(for: entry) {
                        Button("Undo…") {
                            showingRevertConfirmation = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.top, 12)
            }
        }
        .padding(DesignTokens.Layout.contentPadding)
        .frame(width: 600)
        .darkroom()
        .confirmationDialog(
            Self.confirmationDetails(for: entry).title,
            isPresented: $showingRevertConfirmation
        ) {
            let details = Self.confirmationDetails(for: entry)
            Button(details.actionLabel, role: details.actionRole) {
                showingRevertConfirmation = false
                dismiss()
                appState.revertHistoryEntry(entry)
            }
            Button("Cancel", role: .cancel) {
                showingRevertConfirmation = false
            }
        } message: {
            Text(Self.confirmationDetails(for: entry).message)
        }
        .task {
            receiptSecurityScope = appState.historyArtifactSecurityScope(destinationRoot: receiptDestinationRoot)
            await loadReceipt()
        }
        .onDisappear {
            receiptSecurityScope?.close()
            receiptSecurityScope = nil
        }
    }

    static func confirmationDetails(
        for entry: RunHistoryEntry
    ) -> (title: String, actionLabel: String, actionRole: ButtonRole?, message: String) {
        (
            title: RunHistoryView.confirmationTitle(for: entry),
            actionLabel: RunHistoryView.confirmationActionLabel(for: entry),
            actionRole: RunHistoryView.confirmationActionRole(for: entry),
            message: RunHistoryView.confirmationMessage(for: entry)
        )
    }

    private func isVideo(_ path: String) -> Bool {
        // Single source of truth for video classification so newly supported
        // formats (e.g. .avi/.mkv/.wmv/.3gp) are recognized here too, instead
        // of drifting from `MediaLibraryRules.videoExtensions`.
        MediaLibraryRules.isVideoFile(path: path)
    }

    @ViewBuilder
    private func statusView(for path: String) -> some View {
        let status = verificationResults[path] ?? .pending
        HStack(spacing: 4) {
            Circle()
                .fill(statusColor(status))
                .frame(width: 6, height: 6)
            Text(LocalizedStringKey(status.rawValue), bundle: .module)
                .font(.caption)
                .foregroundStyle(statusColor(status))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(statusColor(status).opacity(0.1), in: Capsule())
    }

    private func statusColor(_ status: VerificationStatus) -> Color {
        switch status {
        case .pending: return DesignTokens.ColorSystem.inkMuted
        case .matching: return DesignTokens.ColorSystem.statusSuccess
        case .mismatch: return DesignTokens.ColorSystem.statusWarning
        case .missing: return DesignTokens.ColorSystem.inkMuted
        case .unavailable: return DesignTokens.ColorSystem.statusWarning
        }
    }

    struct LoadedReceipt: Sendable {
        let metadata: ReceiptMetadata
        let transfers: [ReceiptVisualItem]
    }

    private func loadReceipt() async {
        // Keep a worker lease even if the sheet closes while disk I/O or JSON
        // decoding is finishing. Never block the main actor on either step.
        let scope = appState.historyArtifactSecurityScope(destinationRoot: receiptDestinationRoot)
        defer { scope?.close() }
        do {
            let content = try await Self.readReceipt(entry: entry)
            guard !Task.isCancelled else { return }
            metadata = content.metadata
            transfers = content.transfers
            errorMessage = nil
        } catch {
            guard !Task.isCancelled else { return }
            appState.runLogStore.append("Receipt read failed at \(entry.path): \(error)")
            if error is DecodingError {
                errorMessage = "Chronoframe couldn’t read this receipt’s format. Keep the receipt file for recovery and contact support."
            } else {
                errorMessage = UserFacingErrorMessage.message(for: error, context: .history)
            }
        }
        hasLoaded = true
    }

    nonisolated static func readReceipt(entry: RunHistoryEntry) async throws -> LoadedReceipt {
        try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: URL(fileURLWithPath: entry.path))
            return try decodeReceipt(data: data, entry: entry)
        }.value
    }

    nonisolated static func decodeReceipt(data: Data, entry: RunHistoryEntry) throws -> LoadedReceipt {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if entry.kind == .dedupeAuditReceipt {
            let receipt = try decoder.decode(DeduplicateAuditReceipt.self, from: data)
            return LoadedReceipt(
                metadata: ReceiptMetadata(title: "Duplicate Cleanup Details", timestamp: receipt.createdAt,
                    status: receipt.status, schemaVersion: receipt.schemaVersion, totalFiles: receipt.items.count,
                    bytesReclaimed: receipt.bytesReclaimed, recoveryState: receipt.recoveryState),
                transfers: receipt.items.map {
                    ReceiptVisualItem(source: $0.originalPath, dest: $0.originalPath, hash: "", sizeBytes: $0.sizeBytes)
                }
            )
        }
        if entry.kind == .reorganizeAuditReceipt {
            let receipt = try decoder.decode(ReorganizeAuditReceipt.self, from: data)
            return LoadedReceipt(
                metadata: ReceiptMetadata(title: "Reorganize Details", timestamp: receipt.startedAt,
                    status: receipt.status, schemaVersion: receipt.schemaVersion, totalFiles: receipt.items.count,
                    bytesReclaimed: nil, recoveryState: nil),
                transfers: receipt.items.map {
                    ReceiptVisualItem(source: $0.sourcePath, dest: $0.destinationPath, hash: $0.hash, sizeBytes: FileIdentity(rawValue: $0.hash)?.size)
                }
            )
        }
        let receipt = try decoder.decode(RevertReceipt.self, from: data)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let timestamp = receipt.timestamp.flatMap { formatter.date(from: $0) }
            ?? receipt.timestamp.flatMap { ISO8601DateFormatter().date(from: $0) }
            ?? entry.createdAt
        return LoadedReceipt(
            metadata: ReceiptMetadata(title: "Copy Details", timestamp: timestamp,
                status: receipt.status ?? "COMPLETED", schemaVersion: receipt.schemaVersion ?? 1,
                totalFiles: receipt.transfers.count, bytesReclaimed: nil, recoveryState: nil),
            transfers: receipt.transfers.map {
                ReceiptVisualItem(source: $0.source, dest: $0.dest, hash: $0.hash, sizeBytes: FileIdentity(rawValue: $0.hash)?.size)
            }
        )
    }

    private func runVerification() async {
        let scope = appState.historyArtifactSecurityScope(destinationRoot: receiptDestinationRoot)
        defer { scope?.close() }
        isVerifying = true
        let items = transfers
        let destinationRoot = receiptDestinationRoot
        await Task.detached(priority: .userInitiated) {
            var results: [String: VerificationStatus] = [:]
            for item in items {
                results[item.dest] = Self.verifyStatus(
                    forDestination: item.dest,
                    expectedHash: item.hash,
                    destinationRoot: destinationRoot
                )
            }
            await MainActor.run {
                self.verificationResults = results
                self.isVerifying = false
            }
        }.value
    }

    /// Verify a single destination file against its receipt hash.
    ///
    /// Finding #8: the descriptor was previously closed only on the success
    /// path, so a `hashIdentity` throw (common on a flaky disk/NAS) leaked the
    /// open file descriptor. `defer` now closes it on every exit, including the
    /// `catch`, keeping descriptor use bounded across many read failures.
    ///
    /// `nonisolated` so the detached verification task can call it off the main
    /// actor (the function touches no view state).
    nonisolated static func verifyStatus(
        forDestination dest: String,
        expectedHash: String,
        fileManager: FileManager = .default,
        hasher: FileIdentityHasher = FileIdentityHasher(),
        presenceChecker: any FilesystemPresenceChecking = POSIXFilesystemPresenceChecker(),
        destinationRoot: String? = nil
    ) -> VerificationStatus {
        // Presence is decided before any open (INV-30): a path that cannot be
        // checked is "Unavailable", never "Missing". An unmounted drive makes
        // every path under it read as missing, so a missing answer counts only
        // while the destination folder itself can be reached (D-FAA-184).
        switch presenceChecker.presence(at: dest) {
        case .exists:
            break
        case .inaccessible:
            return .unavailable
        case .missing:
            if let destinationRoot, presenceChecker.presence(at: destinationRoot) != .exists {
                return .unavailable
            }
            return .missing
        }
        if expectedHash.isEmpty {
            return .matching
        }
        let fd = Darwin.open(dest, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else {
            return .mismatch
        }
        defer { Darwin.close(fd) }

        var fdStat = stat()
        guard fstat(fd, &fdStat) == 0 else {
            return .mismatch
        }
        do {
            let identity = try hasher.hashIdentity(descriptor: fd, size: Int64(fdStat.st_size))
            return identity.rawValue == expectedHash ? .matching : .mismatch
        } catch {
            return .mismatch
        }
    }
}
