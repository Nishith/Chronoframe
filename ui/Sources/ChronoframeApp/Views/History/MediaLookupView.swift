#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import AppKit
import SwiftUI

/// "Find a Photo" (FAA C-11): the History mode that answers "where did
/// Chronoframe put IMG_1234?" from the lookup index. The search field is
/// History's own; this view reads the name from the store's query and lists
/// every copy Chronoframe recorded under that name. Row wording is pure and
/// static so it can be tested without rendering.
struct MediaLookupView: View {
    @ObservedObject private var store: MediaLookupStore
    let historyEntries: [RunHistoryEntry]
    let historyDestinationRoot: String
    let onOpenReceipt: (RunHistoryEntry) -> Void

    /// How long typing must pause before the index is queried.
    private static let debounce: Duration = .milliseconds(300)

    init(
        store: MediaLookupStore,
        historyEntries: [RunHistoryEntry],
        historyDestinationRoot: String,
        onOpenReceipt: @escaping (RunHistoryEntry) -> Void
    ) {
        self._store = ObservedObject(wrappedValue: store)
        self.historyEntries = historyEntries
        self.historyDestinationRoot = historyDestinationRoot
        self.onOpenReceipt = onOpenReceipt
    }

    // MARK: - Pure copy

    /// Where the file is now: its destination path, or a plain statement that
    /// nothing was copied.
    static func whereLine(for hit: MediaLookupHit) -> String {
        if let path = hit.destinationPath, !path.isEmpty { return path }
        return AppLocalization.string("No copy was made")
    }

    /// Which copy the row describes, named by the copy's finish time.
    static func copyLine(for hit: MediaLookupHit) -> String {
        let date = dateText(hit.runFinishedAt)
        switch hit.outcome {
        case .copiedVerified:
            return AppLocalization.format("Copied on %@", date)
        case .alreadyPresent, .skipped:
            return AppLocalization.format("Already in your library on %@", date)
        default:
            return "\(RunOutcomeCopy.outcomeTitle(hit.outcome)) · \(date)"
        }
    }

    /// The date style History's own rows use.
    static func dateText(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    /// "From Apple Photos" for a Photos import, else the folder it came from.
    static func sourceLine(for hit: MediaLookupHit) -> String {
        if hit.sourceKind == .applePhotos {
            return AppLocalization.string("From Apple Photos")
        }
        return URL(fileURLWithPath: hit.sourcePath).deletingLastPathComponent().path
    }

    static func roleLabel(for hit: MediaLookupHit) -> String? {
        RunOutcomeCopy.roleLabel(hit.role)
    }

    /// Only a file confirmed present can be shown in Finder; an unchecked,
    /// missing or unreachable copy cannot.
    static func canReveal(_ presence: MediaLookupPresence?) -> Bool {
        presence == .present
    }

    /// nil while a hit's presence has not been evaluated, and when no copy was
    /// made, so the row never guesses "Missing".
    static func presenceBadgeTitle(for presence: MediaLookupPresence?) -> String? {
        guard let presence, presence != .notApplicable else { return nil }
        return RunOutcomeCopy.presenceTitle(presence)
    }

    static func presenceHelp(for presence: MediaLookupPresence?) -> String? {
        guard presence == .unavailable else { return nil }
        return AppLocalization.string("Chronoframe can't reach this folder or drive right now.")
    }

    /// The receipt row's "Open Receipt" target: the `.auditReceipt` entry in
    /// the History list that has the hit's receipt path, only while History
    /// shows the hit's own destination.
    static func receiptEntry(
        for hit: MediaLookupHit,
        in entries: [RunHistoryEntry],
        historyDestinationRoot: String
    ) -> RunHistoryEntry? {
        guard let relativePath = hit.receiptRelativePath,
              sameFolder(hit.destinationRoot, historyDestinationRoot)
        else { return nil }
        return entries.first { $0.kind == .auditReceipt && $0.relativePath == relativePath }
    }

    /// The destination's folder name when the hit belongs to a destination
    /// other than the one History is showing.
    static func otherDestinationName(for hit: MediaLookupHit, historyDestinationRoot: String) -> String? {
        guard !sameFolder(hit.destinationRoot, historyDestinationRoot) else { return nil }
        return URL(fileURLWithPath: hit.destinationRoot).lastPathComponent
    }

    private static func sameFolder(_ lhs: String, _ rhs: String) -> Bool {
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        return URL(fileURLWithPath: lhs).standardizedFileURL.path
            == URL(fileURLWithPath: rhs).standardizedFileURL.path
    }

    /// What to show instead of a list. `nil` while a search runs, when there
    /// are hits to list, and while the typed name has not been searched yet
    /// (the search is debounced), so "no match" never flashes before a search.
    static func placeholder(
        queryName: String,
        lastSearchedName: String?,
        hasHits: Bool,
        isSearching: Bool,
        statusMessage: String?
    ) -> (title: String, message: String)? {
        if hasHits || isSearching { return nil }
        let title = "Find a Photo"
        if let statusMessage, !statusMessage.isEmpty {
            return (title, statusMessage)
        }
        let typed = queryName.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty {
            return (title, "Type an original file name to see where Chronoframe put it.")
        }
        guard let lastSearchedName,
              lastSearchedName.trimmingCharacters(in: .whitespacesAndNewlines) == typed
        else { return nil }
        return (title, "No file with that name is in Chronoframe's records. Chronoframe knows only the files from copies it made.")
    }

    /// The note under a cut-off list. The template is looked up first and the
    /// locale-formatted limit filled in afterwards.
    static func truncatedNote(limit: Int) -> String {
        AppLocalization.format(
            "Showing the first %@ results. Type more of the name to narrow the list.",
            limit.formatted()
        )
    }

    static var searchingLabel: String {
        AppLocalization.string("Searching")
    }

    // MARK: - View

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Layout.sectionSpacing) {
                if !store.hits.isEmpty, let status = store.statusMessage, !status.isEmpty {
                    Text(verbatim: status)
                        .scaledFont(.subtitle)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let placeholder = Self.placeholder(
                    queryName: store.query.nameContains,
                    lastSearchedName: store.lastCompletedName,
                    hasHits: !store.hits.isEmpty,
                    isSearching: store.isSearching,
                    statusMessage: store.statusMessage
                ) {
                    EmptyStateView(
                        title: placeholder.title,
                        message: .key(placeholder.message),
                        systemImage: "magnifyingglass"
                    )
                } else if store.hits.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 160)
                        .accessibilityLabel(Text(Self.searchingLabel))
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(store.hits) { hit in
                            MediaLookupRow(
                                hit: hit,
                                presence: store.presence[hit.id],
                                isSearching: store.isSearching,
                                receipt: Self.receiptEntry(
                                    for: hit,
                                    in: historyEntries,
                                    historyDestinationRoot: historyDestinationRoot
                                ),
                                otherDestination: Self.otherDestinationName(
                                    for: hit,
                                    historyDestinationRoot: historyDestinationRoot
                                ),
                                onOpenReceipt: onOpenReceipt,
                                onCheckPresence: { await store.refreshPresence(for: hit) }
                            )
                        }
                    }
                    if store.isTruncated {
                        Text(verbatim: Self.truncatedNote(limit: store.query.limit))
                            .scaledFont(.subtitle)
                            .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier(AccessibilityIdentifiers.historyFindTruncated)
                    }
                }
            }
            .padding(DesignTokens.Layout.contentPadding)
            .frame(maxWidth: DesignTokens.Layout.archiveMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        // A new task per name cancels the previous one, so only a pause in
        // typing reaches the index.
        .task(id: store.query.nameContains) {
            try? await Task.sleep(for: Self.debounce)
            guard !Task.isCancelled else { return }
            await store.search()
        }
    }
}

private struct MediaLookupRow: View {
    let hit: MediaLookupHit
    let presence: MediaLookupPresence?
    let isSearching: Bool
    let receipt: RunHistoryEntry?
    let otherDestination: String?
    let onOpenReceipt: (RunHistoryEntry) -> Void
    let onCheckPresence: () async -> Void

    /// Re-runs when a search ends so a row beyond the first 200 hits, which the
    /// search itself does not check, is checked once it is on screen.
    private struct PresenceCheckKey: Hashable {
        let hitID: String
        let isSearching: Bool
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: hit.sourceName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let role = MediaLookupView.roleLabel(for: hit) {
                        Text(verbatim: role)
                            .font(.caption2)
                            .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    }
                }
                Text(verbatim: MediaLookupView.whereLine(for: hit))
                    .font(.caption)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(verbatim: MediaLookupView.copyLine(for: hit))
                    .font(.caption)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                Text(verbatim: MediaLookupView.sourceLine(for: hit))
                    .font(.caption2)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let otherDestination {
                    Label {
                        Text(verbatim: otherDestination)
                    } icon: {
                        Image(systemName: "externaldrive")
                    }
                    .font(.caption2)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 8) {
                if let badge = MediaLookupView.presenceBadgeTitle(for: presence) {
                    MeridianStatusBadge(title: badge, tint: tint)
                        .help(MediaLookupView.presenceHelp(for: presence) ?? "")
                }
                HStack(spacing: 8) {
                    if let receipt {
                        Button("Open Receipt") {
                            onOpenReceipt(receipt)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Open Receipt")
                        .accessibilityIdentifier(AccessibilityIdentifiers.historyFindOpenReceipt)
                    }
                    Button("Reveal in Finder") {
                        if let path = hit.destinationPath, !path.isEmpty {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!MediaLookupView.canReveal(presence))
                    .accessibilityLabel("Reveal in Finder")
                    .accessibilityIdentifier(AccessibilityIdentifiers.historyFindReveal)
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(DesignTokens.ColorSystem.hairline.opacity(0.15))
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifiers.historyFindRow)
        .task(id: PresenceCheckKey(hitID: hit.id, isSearching: isSearching)) {
            guard presence == nil, !isSearching else { return }
            await onCheckPresence()
        }
    }

    private var tint: SwiftUI.Color {
        switch presence {
        case .present:
            return DesignTokens.ColorSystem.statusSuccess
        case .missing:
            return DesignTokens.ColorSystem.statusWarning
        case .unavailable, .notApplicable, nil:
            return DesignTokens.ColorSystem.inkMuted
        }
    }
}
