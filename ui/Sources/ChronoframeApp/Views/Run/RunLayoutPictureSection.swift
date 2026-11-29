#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import SwiftUI

/// The folder picture on a ready preview (C-25): how the new files will be
/// arranged, with real counts, in three layouts the person can pick between.
///
/// Choosing a card only changes the folder-layout preference and re-runs the
/// preview (D-FRX-18). Nothing is copied, and the source is never written.
struct RunLayoutPictureSection: View {
    let model: RunWorkspaceModel
    let appState: AppState
    @ObservedObject private var preferencesStore: PreferencesStore
    @ObservedObject private var runSessionStore: RunSessionStore
    @ObservedObject private var deduplicateSessionStore: DeduplicateSessionStore

    init(model: RunWorkspaceModel, appState: AppState) {
        self.model = model
        self.appState = appState
        self._preferencesStore = ObservedObject(wrappedValue: appState.preferencesStore)
        self._runSessionStore = ObservedObject(wrappedValue: appState.runSessionStore)
        self._deduplicateSessionStore = ObservedObject(wrappedValue: appState.deduplicateSessionStore)
    }

    private var metrics: RunMetrics { model.context.metrics }

    /// A watched-source or Apple Photos import preview. Rebuilding the preview
    /// from Setup would discard that import, so no card is offered for it.
    private var hasActiveImport: Bool {
        appState.hasActiveWatchedImport || appState.hasActivePhotosImport
    }

    private var canChooseLayout: Bool {
        !runSessionStore.isRunning && !deduplicateSessionStore.isWorking
    }

    var body: some View {
        let cards = LayoutPictureModel.cards(
            newFilesByMonth: metrics.newFilesByMonth,
            selected: preferencesStore.folderStructure
        )
        if !metrics.newFilesByMonth.isEmpty {
            DarkroomPanel(variant: .panel) {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                    Text("How your library will be arranged")
                        .scaledFont(.cardTitle)
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)

                    if let line = Self.layoutLine(
                        for: preferencesStore.folderStructure,
                        hasActiveImport: hasActiveImport
                    ) {
                        Text(line)
                            .scaledFont(.body)
                            .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    } else {
                        HStack(alignment: .top, spacing: DesignTokens.Spacing.md) {
                            ForEach(cards) { card in
                                cardButton(card)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("You can change this later with Reorganize, which needs the unlock.")
                            .scaledFont(.label)
                            .foregroundStyle(DesignTokens.ColorSystem.captionText)
                            .fixedSize(horizontal: false, vertical: true)

                        if metrics.duplicateCount > 0 {
                            Text(Self.duplicateCaption(count: metrics.duplicateCount))
                                .scaledFont(.label)
                                .foregroundStyle(DesignTokens.ColorSystem.captionText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private func cardButton(_ card: LayoutPictureCard) -> some View {
        Button {
            let chosen = card.structure
            guard Self.shouldRestartPreview(
                current: preferencesStore.folderStructure,
                chosen: chosen,
                isRunning: runSessionStore.isRunning,
                isDedupeWorking: deduplicateSessionStore.isWorking,
                hasActiveImport: hasActiveImport,
                canStartPreview: appState.canStartRun
            ) else { return }
            preferencesStore.folderStructure = chosen
            Task { await appState.startPreview() }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(card.title)
                    .scaledFont(.subtitle, weight: .bold)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)

                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(card.lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .scaledFont(.mono)
                            .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                            .lineLimit(1)
                    }
                }

                Text(card.footer)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.captionText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DesignTokens.Spacing.md)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(DesignTokens.ColorSystem.imageStage.opacity(0.4))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        card.isSelected ? DesignTokens.ColorSystem.accentWaypoint : DesignTokens.ColorSystem.hairline,
                        lineWidth: card.isSelected ? 2 : 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!canChooseLayout)
        .accessibilityIdentifier(AccessibilityIdentifiers.layoutPicture(card.structure.rawValue))
        .accessibilityAddTraits(card.isSelected ? .isSelected : [])
    }

    // MARK: - Pure helpers

    /// True only when choosing `chosen` will really rebuild the preview, so the
    /// preference is never changed under a preview that stays as it was: a
    /// different layout, no run or duplicate cleanup in progress, no import
    /// preview (which a Setup preview would discard), and the same readiness
    /// `AppState.startPreview()` itself requires (`canStartPreview`).
    static func shouldRestartPreview(
        current: FolderStructure,
        chosen: FolderStructure,
        isRunning: Bool,
        isDedupeWorking: Bool,
        hasActiveImport: Bool,
        canStartPreview: Bool
    ) -> Bool {
        chosen != current && !isRunning && !isDedupeWorking && !hasActiveImport && canStartPreview
    }

    /// `Layout: {title}. Change it in Settings.` for the layouts the picture does
    /// not offer, and for any layout while an import preview is shown; `nil`
    /// when the cards are offered.
    static func layoutLine(for structure: FolderStructure, hasActiveImport: Bool = false) -> String? {
        guard hasActiveImport || !LayoutPictureModel.offered.contains(structure) else { return nil }
        return AppLocalization.format("Layout: %@. Change it in Settings.", FolderLayoutPresentation.title(structure))
    }

    /// `{duplicateCount} exact copies go to a separate Duplicate folder.`
    static func duplicateCaption(count: Int) -> String {
        count == 1
            ? AppLocalization.string("1 exact copy goes to a separate Duplicate folder.")
            : AppLocalization.format("%@ exact copies go to a separate Duplicate folder.", count.formatted())
    }
}
