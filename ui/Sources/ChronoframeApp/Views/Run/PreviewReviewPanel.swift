#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import AppKit
import SwiftUI
import QuickLook

struct PreviewReviewPanel: View {
    let model: RunWorkspaceModel
    @ObservedObject var store: PreviewReviewStore
    let appState: AppState

    @State private var selectedItemPath: String? = nil
    @State private var quickLookURL: URL? = nil
    @State private var isShowingFixClock = false

    private var reviewFilterPicker: some View {
        Picker("Review Filter", selection: $store.filter) {
            ForEach(PreviewReviewFilter.allCases) { filter in
                Text(filter.title).tag(filter)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MeridianSurfaceCard(style: .inner, tint: model.context.previewReviewIsStale ? DesignTokens.Color.warning : DesignTokens.Color.sky) {
                VStack(alignment: .leading, spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 12) {
                            headerText
                            Spacer()
                            headerButtons
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            headerText
                            HStack(spacing: 12) { headerButtons }
                        }
                    }

                    if let message = store.batchMessage ?? store.batchNotice.map(BatchClockCopy.noticeMessage) {
                        Text(verbatim: message)
                            .scaledFont(.label)
                            .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 10) {
                        ForEach(model.previewReviewSummaryTiles) { tile in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(LocalizedStringKey(tile.title), bundle: .module)
                                    .scaledFont(.label)
                                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                                Text(tile.value)
                                    .scaledFont(.cardTitle)
                                    .monospacedDigit()
                                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }

            // Five segments are wider than the pane once the titles are German
            // ("Widersprüchliche Datumsangaben"); a segmented control reports
            // that width and pushes the whole page past the window. Fall back
            // to a menu when it does not fit.
            ViewThatFits(in: .horizontal) {
                reviewFilterPicker.pickerStyle(.segmented)
                reviewFilterPicker.pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier(AccessibilityIdentifiers.previewReviewFilter)

            if store.isLoading {
                ProgressView("Loading review items...")
            } else if let errorMessage = store.errorMessage {
                EmptyStateView(
                    title: "Review Could Not Load",
                    message: .verbatim(errorMessage),
                    systemImage: "exclamationmark.triangle"
                )
            } else if store.items.isEmpty {
                EmptyStateView(
                    title: "Nothing to Review Yet",
                    message: "Preview the plan to see what would be copied.",
                    systemImage: "doc.text.magnifyingglass"
                )
            } else if store.filteredItems.isEmpty {
                EmptyStateView(
                    title: "Nothing in This Filter",
                    message: "Choose a different filter to inspect more preview items.",
                    systemImage: "line.3.horizontal.decrease.circle"
                )
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(store.filteredItems.prefix(250)) { item in
                        PreviewReviewRow(
                            item: item,
                            store: store,
                            isSelected: selectedItemPath == item.sourcePath,
                            onSelect: { selectedItemPath = item.sourcePath }
                        )
                    }
                }
                .background {
                    Button("") {
                        if let path = selectedItemPath {
                            quickLookURL = URL(fileURLWithPath: path)
                        }
                    }
                    .keyboardShortcut(.space, modifiers: [])
                    .buttonStyle(.plain)
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .quickLookPreview($quickLookURL)
            }
        }
        .sheet(isPresented: $isShowingFixClock) {
            if let context = appState.batchClockContext {
                BatchClockSheet(
                    items: store.items,
                    context: context,
                    store: store,
                    openSourceScope: { await appState.batchClockSourceAccess() }
                )
            }
        }
    }

    private var headerText: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Review Before Copying")
                .scaledFont(.cardTitle)
            Text(headerMessage)
                .scaledFont(.subtitle)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
        }
    }

    @ViewBuilder
    private var headerButtons: some View {
        Button {
            Task { await appState.startPreview() }
        } label: {
            Label("Rebuild Preview", systemImage: "arrow.triangle.2.circlepath")
        }
        .disabled(!appState.canPreview)

        Button {
            isShowingFixClock = true
        } label: {
            Label("Fix Camera Clock…", systemImage: "clock.arrow.2.circlepath")
        }
        .disabled(
            store.items.isEmpty || store.isLoading || store.isBatchWorkPending
                || store.rowsAreOutOfDate || appState.batchClockContext == nil
        )
        .accessibilityIdentifier(AccessibilityIdentifiers.previewReviewFixClock)

        if store.lastBatch != nil {
            Button {
                Task { _ = await store.undoLastBatch() }
            } label: {
                Text("Undo Last Batch")
            }
            .disabled(store.isBatchWorkPending)
            .accessibilityIdentifier(AccessibilityIdentifiers.previewReviewUndoBatch)
        }

        Button {
            Task { await store.acceptVisibleSuggestions() }
        } label: {
            Label("Accept Visible Events", systemImage: "text.badge.checkmark")
        }
        .disabled(
            store.rowsAreOutOfDate || store.isBatchWorkPending
                || !store.filteredItems.contains { $0.eventSuggestion?.suggestedName != nil }
        )
    }

    /// The row editors wait while a camera-clock write is queued: the rows do not
    /// show its result yet.
    static func rowEditorsAreDisabled(rowsAreOutOfDate: Bool, isBatchWorkPending: Bool) -> Bool {
        rowsAreOutOfDate || isBatchWorkPending
    }

    /// Resolves the text-field value for a row from the store's current item so
    /// undoing an accepted event name clears the editor instead of keeping stale
    /// `@State` text (CF-54).
    static func syncedEventName(for item: PreviewReviewItem) -> String {
        item.acceptedEventName ?? item.eventSuggestion?.suggestedName ?? ""
    }

    /// The text-field value after `item` changes: follows the store only when
    /// the row's event name itself changed (an undo, an accept), so text the
    /// person is still typing survives an unrelated change such as a new date.
    static func resyncedEventName(
        current: String,
        from oldItem: PreviewReviewItem,
        to newItem: PreviewReviewItem
    ) -> String {
        let oldName = syncedEventName(for: oldItem)
        let newName = syncedEventName(for: newItem)
        return oldName == newName ? current : newName
    }

    private var headerMessage: String {
        Self.headerMessage(
            rowsAreOutOfDate: store.rowsAreOutOfDate,
            isStale: store.isStale,
            needsAttentionCount: store.summary.needsAttentionCount
        )
    }

    static func headerMessage(rowsAreOutOfDate: Bool, isStale: Bool, needsAttentionCount: Int) -> String {
        if rowsAreOutOfDate {
            return String(localized: "The dates shown may be out of date. Rebuild the preview to keep editing.", bundle: .module)
        }
        if isStale {
            return String(localized: "Your changes are saved. Rebuild the preview before copying.", bundle: .module)
        }
        if needsAttentionCount > 0 {
            return PluralPhrases.itemsNeedAttention(needsAttentionCount)
        }
        return String(localized: "The plan is ready to inspect. Originals stay untouched.", bundle: .module)
    }
}

struct PreviewReviewRow: View {
    /// The button titles, so a layout test can lay the row out with another language's words.
    struct Titles {
        /// Nil names the alternative's own source: "Use Google Takeout Date".
        var useAlternative: LocalizedStringKey?
        var keep: LocalizedStringKey = "Keep This Date"
        var save: LocalizedStringKey = "Save"
    }

    let item: PreviewReviewItem
    @ObservedObject var store: PreviewReviewStore
    let isSelected: Bool
    let titles: Titles
    let onSelect: () -> Void

    @State private var selectedDate: Date
    @State private var eventName: String

    init(
        item: PreviewReviewItem,
        store: PreviewReviewStore,
        isSelected: Bool,
        titles: Titles = Titles(),
        onSelect: @escaping () -> Void
    ) {
        self.item = item
        self.store = store
        self.isSelected = isSelected
        self.titles = titles
        self.onSelect = onSelect
        self._selectedDate = State(initialValue: Self.pickerDay(for: item) ?? Self.todayPickerDay())
        self._eventName = State(initialValue: PreviewReviewPanel.syncedEventName(for: item))
    }

    /// Midnight UTC of the day the row shows, which is the value the picker works in.
    private static func pickerDay(for item: PreviewReviewItem) -> Date? {
        item.resolvedDate.map {
            ReviewDateDay.utcMidnight(
                of: $0,
                source: item.dateSource,
                bucketTimeZoneOffsetSeconds: item.bucketTimeZoneOffsetSeconds
            )
        }
    }

    private static func todayPickerDay() -> Date {
        ReviewDateDay.utcMidnight(of: Date(), in: .current)
    }

    var body: some View {
        MeridianSurfaceCard(style: .inner, tint: isSelected ? DesignTokens.Color.sky : tint) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    PreviewReviewThumbnail(path: item.sourcePath)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(URL(fileURLWithPath: item.sourcePath).lastPathComponent)
                            .scaledFont(.subtitle, weight: .semibold)
                            .lineLimit(1)

                        Text(item.sourcePath)
                            .scaledFont(.mono)
                            .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        HStack(spacing: 8) {
                            Label(LocalizedStringKey(item.status.title), systemImage: statusSymbol)
                            Text("\(AppLocalization.string(item.dateSource.title)) · \(AppLocalization.string(item.dateConfidence.title))")
                            if !item.issues.isEmpty {
                                Text(item.issues.map { AppLocalization.string($0.title) }.joined(separator: ", "))
                            }
                        }
                        .scaledFont(.label)
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)

                        if let summary = PreviewReviewDateText.alternativeSummary(for: item) {
                            Text(summary.text)
                                .scaledFont(.label)
                                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                                .accessibilityLabel(summary.accessibility)
                        }

                    }

                    Spacer(minLength: 12)
                }

                visualPlan

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 10) {
                        editorControls
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        editorControls
                    }
                }
                .disabled(PreviewReviewPanel.rowEditorsAreDisabled(
                    rowsAreOutOfDate: store.rowsAreOutOfDate,
                    isBatchWorkPending: store.isBatchWorkPending
                ))
            }
        }
        // Resync @State after Save. SwiftUI initialises @State only on
        // first construction, so when the store rebuilds `item` with a
        // new `acceptedEventName`/`resolvedDate` and the row keeps the
        // same identity (same `item.id`), the DatePicker/TextField
        // bindings stay attached to the stale values. Mirror the
        // backing values from `item` whenever it changes.
        //
        // Using the two-arg `onChange(of:perform:)` form because
        // the package targets macOS 14+.
        .onChange(of: item) { oldItem, newItem in
            selectedDate = Self.pickerDay(for: newItem) ?? selectedDate
            eventName = PreviewReviewPanel.resyncedEventName(current: eventName, from: oldItem, to: newItem)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onSelect()
        }
        .contextMenu {
            Button("Reveal in Finder") {
                NSWorkspace.shared.selectFile(item.sourcePath, inFileViewerRootedAtPath: "")
            }
        }
    }

    private var visualPlan: some View {
        HStack(alignment: .top, spacing: 10) {
            planEndpoint(title: "Original", path: item.sourcePath, systemImage: "folder")
            Image(systemName: "arrow.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .padding(.top, 18)
            planEndpoint(
                title: destinationTitle,
                path: item.plannedDestinationPath ?? destinationFallback,
                systemImage: item.status == .alreadyInDestination ? "tray.full" : "folder.badge.plus"
            )
        }
        .padding(8)
        .background(DesignTokens.ColorSystem.hairline.opacity(0.35), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Preview plan from \(item.sourcePath) to \(item.plannedDestinationPath ?? destinationFallback)")
    }

    private var destinationTitle: String {
        switch item.status {
        case .ready:
            return String(localized: "Will Copy To", bundle: .module)
        case .alreadyInDestination:
            return String(localized: "Already There", bundle: .module)
        case .duplicate:
            return String(localized: "Set Aside as a Copy", bundle: .module)
        case .hashError:
            return String(localized: "Needs Attention", bundle: .module)
        }
    }

    private var destinationFallback: String {
        switch item.status {
        case .alreadyInDestination:
            return String(localized: "Your organized library already has this file", bundle: .module)
        case .duplicate:
            return String(localized: "This exact copy will be set aside in the Duplicate folder", bundle: .module)
        case .hashError:
            return String(localized: "Chronoframe needs a readable file before it can plan this item", bundle: .module)
        case .ready:
            return String(localized: "Destination path will appear after preview rebuild", bundle: .module)
        }
    }

    private func planEndpoint(title: String, path: String, systemImage: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(title), bundle: .module)
                    .scaledFont(.label, weight: .semibold)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                Text(path)
                    .scaledFont(.mono)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var editorControls: some View {
        // The picker works in UTC: its value is midnight UTC of the chosen day, which
        // is exactly what the planner files by (see `ReviewDateDay`).
        DatePicker("Date", selection: $selectedDate, displayedComponents: [.date])
            .labelsHidden()
            .environment(\.timeZone, ReviewDateDay.bucketTimeZone(for: .userOverride, bucketTimeZoneOffsetSeconds: nil))
            .frame(width: 150)

        if let alternative = item.alternativeDate {
            Button {
                Task {
                    await store.saveOverride(
                        for: item,
                        captureDate: ReviewDateDay.utcMidnight(of: alternative.date, source: alternative.source),
                        eventName: item.acceptedEventName,
                        actionName: "Use Alternative Date"
                    )
                }
            } label: {
                Label(
                    titles.useAlternative ?? "Use \(AppLocalization.string(alternative.source.title)) Date",
                    systemImage: "calendar.badge.checkmark"
                )
            }
            .layoutProbe(.previewReviewUseAlternativeDate)
            .accessibilityLabel("Use \(AppLocalization.string(alternative.source.title)) date, \(PreviewReviewDateText.string(for: alternative.date, source: alternative.source))")
            .accessibilityIdentifier("previewReviewUseAlternativeDate")
        }

        if item.issues.contains(.conflictingDates), let chosen = item.resolvedDate {
            Button {
                Task { await store.keepCurrentDate(for: item) }
            } label: {
                Label(titles.keep, systemImage: "checkmark.seal")
            }
            .layoutProbe(.previewReviewKeepDate)
            .disabled(item.identityRawValue == nil)
            .accessibilityLabel("Keep \(AppLocalization.string(item.dateSource.title)) date, \(PreviewReviewDateText.string(for: chosen, source: item.dateSource, bucketTimeZoneOffsetSeconds: item.bucketTimeZoneOffsetSeconds))")
            .accessibilityIdentifier("previewReviewKeepDate")
        }

        TextField("Event", text: $eventName)
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 140, maxWidth: 220)
            // The field only grows into what the buttons leave; otherwise it cuts their titles off.
            .layoutPriority(-1)

        Button {
            Task {
                await store.saveRowEdit(for: item, pickedDay: selectedDate, eventName: eventName)
            }
        } label: {
            Label(titles.save, systemImage: "checkmark.circle")
        }
        .disabled(item.identityRawValue == nil)

        if item.eventSuggestion?.suggestedName != nil {
            Button {
                Task { await store.acceptSuggestion(for: item) }
            } label: {
                Label("Accept Event", systemImage: "text.badge.checkmark")
            }
        }
    }

    private var tint: Color {
        if item.issues.contains(.hashError) {
            return DesignTokens.Color.danger
        }
        if item.needsAttention || item.status == .duplicate {
            return DesignTokens.Color.warning
        }
        if item.status == .alreadyInDestination {
            return DesignTokens.Color.inkMuted
        }
        return DesignTokens.Status.ready
    }

    private var statusSymbol: String {
        switch item.status {
        case .ready:
            return "checkmark.circle"
        case .alreadyInDestination:
            return "tray.full"
        case .duplicate:
            return "doc.on.doc"
        case .hashError:
            return "exclamationmark.triangle"
        }
    }
}

private struct PreviewReviewThumbnail: View {
    let path: String
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(.quaternary)

            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        // Decorative: the row beside it names the file.
        .accessibilityHidden(true)
        .task(id: path) {
            image = nil
            guard let cgImage = await ThumbnailRenderer.cgImage(
                for: URL(fileURLWithPath: path),
                size: CGSize(width: 52, height: 52),
                scale: NSScreen.main?.backingScaleFactor ?? 2
            ) else {
                return
            }
            image = NSImage(cgImage: cgImage, size: NSSize(width: 52, height: 52))
        }
    }
}
