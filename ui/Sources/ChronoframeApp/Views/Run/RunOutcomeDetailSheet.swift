#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import AppKit
import SwiftUI

/// "Every File in This Copy" (FAA C-08): one row per file Chronoframe found,
/// from the run outcome record written next to the receipt. The first line is
/// the accounted-for sentence the caller already shows, passed in verbatim; the
/// sheet has no total of its own (D-FAA-120). It lists what the copy did, not
/// whether each file is still there (D-FAA-111).
struct RunOutcomeDetailSheet: View {
    let appState: AppState
    let recordPath: String
    /// The shipped accounted-for sentence, verbatim; nil when opened from History.
    let accountingLine: String?
    /// The copy's final metrics, for the comparison against the record; nil from
    /// History, where there is no summary to compare against.
    let metrics: RunMetrics?

    @Environment(\.dismiss) private var dismiss
    @State private var record: RunOutcomeRecord?
    @State private var didFailToLoad = false
    @State private var filter: Filter = .all
    @State private var searchText = ""
    @State private var recordSecurityScope: SecurityScopedFolderAccess?

    private var recordDestinationRoot: String {
        URL(fileURLWithPath: recordPath).deletingLastPathComponent().deletingLastPathComponent().path
    }

    // MARK: - Pure model

    enum Filter: String, CaseIterable, Identifiable {
        case all, copied, alreadyThere, notCopied, waiting, leftOut

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return AppLocalization.string("All")
            case .copied: return AppLocalization.string("Copied")
            case .alreadyThere: return AppLocalization.string("Already There")
            case .notCopied: return AppLocalization.string("Not copied")
            case .waiting: return AppLocalization.string("Waiting")
            case .leftOut: return AppLocalization.string("Left Out")
            }
        }
    }

    struct Row: Identifiable, Equatable {
        enum Content: Equatable {
            case item(RunOutcomeItem)
            /// A file discovery left out (`reason` set) or a folder it could not open (`reason` nil).
            case leftOut(path: String, reason: RunExclusionReason?)
            /// "and N more": the list was capped; the counts are complete.
            case more(count: Int)
        }

        let id: String
        let content: Content
        /// Sidecars and edited versions sit under their owner.
        let isIndented: Bool
    }

    struct Notes: Equatable {
        var partial: String?
        var mismatch: String?
        var unresolved: String?
    }

    /// Whether "Rebuild Preview" would preview the record's own folders. It
    /// previews whatever Setup holds, so the record's source and destination
    /// must be the Setup ones (compared as standardized paths; an empty Setup
    /// folder never matches).
    nonisolated static func canRebuildPreview(
        record: RunOutcomeRecord,
        setupSourcePath: String,
        setupDestinationPath: String
    ) -> Bool {
        func standardized(_ path: String) -> String? {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return URL(fileURLWithPath: trimmed).standardizedFileURL.path
        }
        guard let source = standardized(setupSourcePath), let destination = standardized(setupDestinationPath) else {
            return false
        }
        return standardized(record.sourceRoot) == source && standardized(record.destinationRoot) == destination
    }

    /// "Waiting" only exists for a free batch.
    nonisolated static func availableFilters(for record: RunOutcomeRecord) -> [Filter] {
        var filters: [Filter] = [.all, .copied, .alreadyThere, .notCopied]
        if record.scope == .freeBatch { filters.append(.waiting) }
        filters.append(.leftOut)
        return filters
    }

    nonisolated static func filteredRows(record: RunOutcomeRecord, filter: Filter, search: String) -> [Row] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ name: String) -> Bool {
            query.isEmpty || name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }

        if filter == .leftOut {
            return leftOutRows(record.exclusions, query: query, matches: matches)
        }

        let outcomes: Set<RunItemOutcome>?
        switch filter {
        case .all: outcomes = nil
        case .copied: outcomes = [.copiedVerified]
        case .alreadyThere: outcomes = [.alreadyPresent, .skipped]
        case .notCopied: outcomes = [.failed, .unreadable, .unresolved, .companionNotCopied]
        case .waiting: outcomes = [.waiting]
        case .leftOut: outcomes = []
        }

        // The record already orders each owner before its edited versions and sidecars.
        return record.items.compactMap { item in
            if let outcomes, !outcomes.contains(item.outcome) { return nil }
            guard matches(item.sourceName) else { return nil }
            return Row(
                id: "item:\(item.sourcePath)",
                content: .item(item),
                isIndented: item.role != .media && item.ownerSourcePath != nil
            )
        }
    }

    /// A path that is both left out and an unreadable folder is one row, under
    /// its left-out reason (D-FAA-134).
    private nonisolated static func leftOutRows(
        _ exclusions: RunDiscoveryExclusions,
        query: String,
        matches: (String) -> Bool
    ) -> [Row] {
        var seen = Set<String>()
        var rows: [Row] = []
        for entry in exclusions.listed where seen.insert(entry.path).inserted {
            rows.append(Row(
                id: "left:\(entry.path)",
                content: .leftOut(path: entry.path, reason: entry.reason),
                isIndented: false
            ))
        }
        for path in exclusions.unassessedDirectories where seen.insert(path).inserted {
            rows.append(Row(
                id: "left:\(path)",
                content: .leftOut(path: path, reason: nil),
                isIndented: false
            ))
        }
        rows = rows.filter { row in
            guard case let .leftOut(path, _) = row.content else { return true }
            return matches(URL(fileURLWithPath: path).lastPathComponent)
        }
        let more = exclusions.total - exclusions.listed.count
        if more > 0, query.isEmpty {
            rows.append(Row(id: "more", content: .more(count: more), isIndented: false))
        }
        return rows
    }

    /// Where "Reveal in Finder" goes: the copy when there is one, else the original.
    nonisolated static func revealPath(for item: RunOutcomeItem) -> String {
        if let destination = item.destinationPath, !destination.isEmpty { return destination }
        return item.sourcePath
    }

    nonisolated static func notes(for record: RunOutcomeRecord, metrics: RunMetrics?) -> Notes {
        var notes = Notes()
        if record.scope == .resumed {
            notes.partial = RunOutcomeCopy.partialNote
        }
        if let metrics {
            let result = RunOutcomeReconciliation.check(record, against: RunAccounting.finished(metrics))
            if !result.agrees {
                notes.mismatch = RunOutcomeCopy.mismatchNote(difference: result.difference)
            }
        }
        let unresolved = record.count(.unresolved, includingCompanions: true)
        if unresolved > 0 {
            notes.unresolved = RunOutcomeCopy.unresolvedNote(count: unresolved)
        }
        return notes
    }

    nonisolated static func loadRecord(atPath path: String) async throws -> RunOutcomeRecord {
        try await Task.detached(priority: .userInitiated) {
            try RunOutcomeRecordIO.read(at: URL(fileURLWithPath: path))
        }.value
    }

    static var loadFailureMessage: String {
        AppLocalization.string("Chronoframe couldn't open the list for this copy. Your copies and the receipt are not affected.")
    }

    // MARK: - View

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if let accountingLine {
                Text(verbatim: accountingLine)
                    .scaledFont(.body)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let record {
                content(for: record)
            } else if didFailToLoad {
                Text(verbatim: Self.loadFailureMessage)
                    .foregroundStyle(DesignTokens.ColorSystem.statusWarning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 8)
                Spacer(minLength: 0)
            } else {
                VStack {
                    ProgressView("Loading the list…")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(DesignTokens.Layout.contentPadding)
        .frame(width: 640, height: 600)
        .darkroom()
        .task {
            recordSecurityScope = appState.historyArtifactSecurityScope(destinationRoot: recordDestinationRoot)
            await load()
        }
        .onDisappear {
            recordSecurityScope?.close()
            recordSecurityScope = nil
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            Text("Every File in This Copy")
                .font(.title2.weight(.bold))
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(DesignTokens.ColorSystem.captionText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier(AccessibilityIdentifiers.runOutcomeDetailClose)
        }
    }

    @ViewBuilder
    private func content(for record: RunOutcomeRecord) -> some View {
        let notes = Self.notes(for: record, metrics: metrics)
        let filters = Self.availableFilters(for: record)
        let rows = Self.filteredRows(record: record, filter: filter, search: searchText)

        VStack(alignment: .leading, spacing: 6) {
            if let partial = notes.partial { noteText(partial) }
            if let mismatch = notes.mismatch { noteText(mismatch) }
            if let unresolved = notes.unresolved {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    noteText(unresolved)
                    Spacer(minLength: 0)
                    // The preview is built from the folders now in Setup, so the
                    // button only belongs to a record of those same folders; a
                    // record opened from History may be for others.
                    if Self.canRebuildPreview(
                        record: record,
                        setupSourcePath: appState.setupStore.sourcePath,
                        setupDestinationPath: appState.setupStore.destinationPath
                    ) {
                        RebuildPreviewFromSetupButton(appState: appState) { dismiss() }
                    }
                }
            }
        }

        // Six segments can be wider than the sheet in German; fall back to a
        // menu when they do not fit, as the Review filter does.
        ViewThatFits(in: .horizontal) {
            filterPicker(filters).pickerStyle(.segmented)
            filterPicker(filters).pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier(AccessibilityIdentifiers.runOutcomeDetailFilter)

        TextField("Search file names", text: $searchText)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("Search file names")
            .accessibilityIdentifier(AccessibilityIdentifiers.runOutcomeDetailSearch)

        if rows.isEmpty {
            Text("Nothing in This Filter")
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // Build only visible rows; a copy can list tens of thousands of files.
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(rows) { row in
                        RunOutcomeRowView(row: row)
                    }
                }
            }
            .accessibilityIdentifier(AccessibilityIdentifiers.runOutcomeDetailList)
        }
    }

    private func filterPicker(_ filters: [Filter]) -> some View {
        Picker("Filter", selection: $filter) {
            ForEach(filters) { option in
                Text(verbatim: option.title).tag(option)
            }
        }
        .accessibilityLabel("Filter")
    }

    private func noteText(_ text: String) -> some View {
        Text(verbatim: text)
            .scaledFont(.subtitle)
            .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func load() async {
        // Hold a worker lease even if the sheet closes while the file is read.
        let scope = appState.historyArtifactSecurityScope(destinationRoot: recordDestinationRoot)
        defer { scope?.close() }
        do {
            let loaded = try await Self.loadRecord(atPath: recordPath)
            guard !Task.isCancelled else { return }
            record = loaded
            didFailToLoad = false
        } catch {
            guard !Task.isCancelled else { return }
            appState.runLogStore.append("Copy summary read failed at \(recordPath): \(error)")
            didFailToLoad = true
        }
    }
}

/// The sheet observes no store, so the button does: it goes off while a run is going and comes
/// back when the run ends.
private struct RebuildPreviewFromSetupButton: View {
    let appState: AppState
    let dismiss: () -> Void
    @ObservedObject private var runSessionStore: RunSessionStore
    @ObservedObject private var setupStore: SetupStore

    init(appState: AppState, dismiss: @escaping () -> Void) {
        self.appState = appState
        self.dismiss = dismiss
        self._runSessionStore = ObservedObject(wrappedValue: appState.runSessionStore)
        self._setupStore = ObservedObject(wrappedValue: appState.setupStore)
    }

    var body: some View {
        Button {
            dismiss()
            Task { await appState.startPreview(fromSetup: true) }
        } label: {
            Label("Rebuild Preview", systemImage: "arrow.triangle.2.circlepath")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!appState.canPreviewFromSetup)
        .accessibilityLabel("Rebuild Preview")
        .accessibilityIdentifier(AccessibilityIdentifiers.runOutcomeDetailRebuildPreview)
    }
}

private struct RunOutcomeRowView: View {
    let row: RunOutcomeDetailSheet.Row

    var body: some View {
        switch row.content {
        case let .item(item):
            itemRow(item)
        case let .leftOut(path, reason):
            leftOutRow(path: path, reason: reason)
        case let .more(count):
            Text(verbatim: RunOutcomeCopy.moreLeftOut(count: count))
                .font(.caption)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        }
    }

    private func itemRow(_ item: RunOutcomeItem) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: symbol(for: item))
                .foregroundStyle(DesignTokens.ColorSystem.captionText)
                .frame(width: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: item.sourceName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let role = RunOutcomeCopy.roleLabel(item.role) {
                        Text(verbatim: role)
                            .font(.caption2)
                            .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    }
                }
                if let destination = item.destinationPath, !destination.isEmpty {
                    Text(verbatim: destination)
                        .font(.caption2)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 8)

            MeridianStatusBadge(
                title: RunOutcomeCopy.outcomeTitle(item.outcome),
                tint: tint(for: item.outcome)
            )
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .padding(.leading, row.isIndented ? 24 : 0)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(DesignTokens.ColorSystem.hairline.opacity(0.15))
        )
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button("Reveal in Finder") {
                NSWorkspace.shared.selectFile(RunOutcomeDetailSheet.revealPath(for: item), inFileViewerRootedAtPath: "")
            }
        }
    }

    private func leftOutRow(path: String, reason: RunExclusionReason?) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: URL(fileURLWithPath: path).lastPathComponent)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: path)
                    .font(.caption2)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            MeridianStatusBadge(
                title: reason.map(RunOutcomeCopy.exclusionTitle) ?? RunOutcomeCopy.unassessedFolderTitle,
                tint: DesignTokens.ColorSystem.inkMuted
            )
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(DesignTokens.ColorSystem.hairline.opacity(0.15))
        )
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button("Reveal in Finder") {
                NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
            }
        }
    }

    private func symbol(for item: RunOutcomeItem) -> String {
        if item.role == .companion { return "doc" }
        return MediaLibraryRules.isVideoFile(path: item.sourcePath) ? "video" : "photo"
    }

    private func tint(for outcome: RunItemOutcome) -> SwiftUI.Color {
        switch outcome {
        case .copiedVerified:
            return DesignTokens.ColorSystem.statusSuccess
        case .alreadyPresent, .skipped:
            return DesignTokens.ColorSystem.inkSecondary
        case .failed, .unreadable:
            return DesignTokens.Color.danger
        case .waiting:
            return DesignTokens.ColorSystem.inkMuted
        case .companionNotCopied, .unresolved:
            return DesignTokens.ColorSystem.statusWarning
        }
    }
}
