#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import SwiftUI

/// "Fix Camera Clock" (BCL C-05): shift every photo by the same amount, or set
/// them all to one day, for a camera whose clock was wrong. The table lists
/// every file the correction would touch before anything is saved. Original
/// files and their dates are never changed; the corrected dates go into
/// Chronoframe's own records.
struct BatchClockSheet: View {
    @StateObject private var model: BatchClockSheetModel

    @Environment(\.dismiss) private var dismiss

    /// The sheet is this narrow in the app's smallest window.
    static let minimumWidth: CGFloat = 900

    private let dateLocale: Locale
    private let movesTitle: String
    private let folderNowTitle: String
    private let columns: BatchClockColumnWidths

    init(
        items: [PreviewReviewItem],
        context: BatchClockContext,
        store: PreviewReviewStore,
        openSourceScope: @escaping BatchClockSheetModel.ScopeOpener = { .notNeeded }
    ) {
        dateLocale = .current
        movesTitle = BatchClockCopy.rowMoves
        folderNowTitle = AppLocalization.string("Folder Now")
        columns = .fitting(locale: .current, movesTitle: movesTitle, folderNowTitle: folderNowTitle)
        _model = StateObject(
            wrappedValue: BatchClockSheetModel(
                items: items,
                context: context,
                applier: .store(store),
                openSourceScope: openSourceScope
            )
        )
    }

    /// Lets a layout test lay out the sheet around a model it prepared, with the
    /// dates, the "moves" title and the widest column title of another language.
    init(model: BatchClockSheetModel, dateLocale: Locale, movesTitle: String, folderNowTitle: String = "Folder Now") {
        self.dateLocale = dateLocale
        self.movesTitle = movesTitle
        self.folderNowTitle = folderNowTitle
        columns = .fitting(locale: dateLocale, movesTitle: movesTitle, folderNowTitle: folderNowTitle)
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Camera Clock Correction")
                .font(.title2.weight(.bold))
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)

            Group {
                correctionSection
                Divider()
                filterSection
                Divider()
                previewSection
            }
            .disabled(model.isApplying)

            footer
        }
        .padding(DesignTokens.Layout.contentPadding)
        .frame(minWidth: Self.minimumWidth, idealWidth: 1_100, minHeight: 640, idealHeight: 780)
        .darkroom()
        .navigationTitle("Camera Clock Correction")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifiers.batchClockSheet)
        .task { await model.prepare() }
    }

    // MARK: - Correction

    private var correctionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Correction", selection: $model.mode) {
                Text("Shift Time").tag(BatchClockSheetModel.Mode.shift)
                Text("Set Date").tag(BatchClockSheetModel.Mode.setDate)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 320)
            .accessibilityIdentifier(AccessibilityIdentifiers.batchClockMode)

            switch model.mode {
            case .shift:
                BatchClockShiftRow(
                    direction: $model.direction,
                    days: $model.days,
                    hours: $model.hours,
                    minutes: $model.minutes,
                    seconds: $model.seconds
                )
                if model.shiftWasClamped {
                    Text(verbatim: BatchClockCopy.shiftClampedNote)
                        .scaledFont(.label)
                        .foregroundStyle(DesignTokens.ColorSystem.statusWarning)
                }
            case .setDate:
                DatePicker("Date", selection: $model.setDate, displayedComponents: .date)
                    .datePickerStyle(.field)
                    .frame(maxWidth: 260, alignment: .leading)
            }

            Text(verbatim: BatchClockCopy.originalsNote)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Which files

    private var filterSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Which Files")
                    .scaledFont(.cardTitle)
                if model.isEverythingSelected {
                    Text(verbatim: BatchClockCopy.everythingInThisPreview)
                        .scaledFont(.subtitle)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                }
            }

            HStack(alignment: .top, spacing: 16) {
                BatchClockFilterList(
                    title: "Folder",
                    searchPrompt: "Search folders",
                    choices: model.visibleFolderChoices,
                    search: $model.folderSearch,
                    selection: $model.selectedFolders
                )
                BatchClockFilterList(
                    title: "Camera",
                    searchPrompt: "Search cameras",
                    choices: model.visibleCameraChoices,
                    search: $model.cameraSearch,
                    selection: $model.selectedCameras
                )
                datesFilter
            }

            Text(verbatim: BatchClockCopy.pairsNote)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var datesFilter: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Dates")
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            dayFilter("First day", day: $model.firstDay, fallback: model.dayBounds?.lowerBound)
            dayFilter("Last day", day: $model.lastDay, fallback: model.dayBounds?.upperBound)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
    }

    private func dayFilter(_ title: LocalizedStringKey, day: Binding<Date?>, fallback: Date?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(title, isOn: Binding(
                get: { day.wrappedValue != nil },
                set: { isOn in day.wrappedValue = isOn ? (fallback ?? Date()) : nil }
            ))
            if let value = day.wrappedValue {
                DatePicker(
                    title,
                    selection: Binding(get: { value }, set: { day.wrappedValue = $0 }),
                    displayedComponents: .date
                )
                .labelsHidden()
                .datePickerStyle(.field)
            }
        }
    }

    // MARK: - Preview

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let summary = model.summaryLine {
                    Text(verbatim: summary)
                        .scaledFont(.subtitle)
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.isPreparing || model.isComputing {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Updating the preview")
                }
                Spacer(minLength: 8)
                Toggle("Only items that move to another folder", isOn: $model.onlyItemsThatMove)
                    .toggleStyle(.checkbox)
            }

            // The dates and the new folder are what the sheet is for, so they keep
            // their full width and File and Folder Now give way.
            Table(model.visibleRows) {
                TableColumn("File") { row in
                    fileCell(row)
                }
                .width(min: columns.file, ideal: columns.file)
                TableColumn("Date Now") { row in
                    plainCell(model.dateNowText(for: row, locale: dateLocale), row: row)
                }
                .width(min: columns.date, ideal: columns.date)
                TableColumn("New Date") { row in
                    plainCell(model.newDateText(for: row, locale: dateLocale), row: row, isSkipped: isSkipped(row))
                }
                .width(min: columns.date, ideal: columns.date)
                TableColumn(Text(verbatim: folderNowTitle)) { row in
                    plainCell(model.folderNowText(for: row), row: row, truncation: .middle)
                }
                .width(min: columns.folderNow, ideal: columns.folderNowIdeal)
                TableColumn("New Folder") { row in
                    newFolderCell(row)
                }
                .width(min: columns.newFolder, ideal: columns.newFolder)
            }
            .frame(minHeight: 200, maxHeight: .infinity)
            .accessibilityLabel("Preview")
        }
        .frame(maxHeight: .infinity)
    }

    private func isSkipped(_ row: BatchClockPreviewRow) -> Bool {
        if case .skipped = row.outcome { return true }
        return false
    }

    private func fileCell(_ row: BatchClockPreviewRow) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: row.fileName)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(row.fileName)
            if let partner = model.partnerLabel(for: row) {
                Text(verbatim: partner)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .rowTint(for: row)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.accessibilityLabel(for: row, locale: dateLocale))
        .accessibilityAddTraits(.isStaticText)
        .accessibilityIdentifier(AccessibilityIdentifiers.batchClockRow)
    }

    private func plainCell(
        _ text: String,
        row: BatchClockPreviewRow,
        isSkipped: Bool = false,
        truncation: Text.TruncationMode = .tail
    ) -> some View {
        Text(verbatim: text)
            .lineLimit(1)
            .truncationMode(truncation)
            .foregroundStyle(isSkipped ? DesignTokens.ColorSystem.inkSecondary : DesignTokens.ColorSystem.inkPrimary)
            .help(text)
            .rowTint(for: row)
            .accessibilityHidden(true)
    }

    private func newFolderCell(_ row: BatchClockPreviewRow) -> some View {
        HStack(spacing: BatchClockColumnWidths.badgeSpacing) {
            Text(verbatim: model.newFolderText(for: row))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(model.newFolderText(for: row))
            if row.movesToAnotherFolder {
                MeridianStatusBadge(
                    title: movesTitle,
                    tint: DesignTokens.ColorSystem.accentAction,
                    isVerbatim: true
                )
            }
        }
        .rowTint(for: row)
        .accessibilityHidden(true)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if let message = model.blockedMessage ?? model.applyMessage {
                    Text(verbatim: message)
                        .scaledFont(.subtitle)
                        .foregroundStyle(DesignTokens.ColorSystem.statusWarning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(verbatim: BatchClockCopy.finalNamesNote)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            }
            Spacer(minLength: 12)
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button {
                Task {
                    if await model.apply() != nil {
                        dismiss()
                    }
                }
            } label: {
                Text(verbatim: PluralPhrases.batchClockApply(model.changeCount))
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canApply)
            .accessibilityIdentifier(AccessibilityIdentifiers.batchClockApply)
        }
    }
}

/// The direction and the four amounts of a time shift. Whole fields move to a
/// second line when they don't fit one, so a unit name never breaks.
struct BatchClockShiftRow: View {
    struct Titles {
        var days: LocalizedStringKey = "Days"
        var hours: LocalizedStringKey = "Hours"
        var minutes: LocalizedStringKey = "Minutes"
        var seconds: LocalizedStringKey = "Seconds"
    }

    @Binding var direction: BatchClockSheetModel.Direction
    @Binding var days: Int
    @Binding var hours: Int
    @Binding var minutes: Int
    @Binding var seconds: Int
    var titles = Titles()

    static let lineSpacing: CGFloat = 8

    var body: some View {
        FlowLayout(horizontalSpacing: 12, verticalSpacing: Self.lineSpacing) {
            Picker("Direction", selection: $direction) {
                Text("Later").tag(BatchClockSheetModel.Direction.later)
                Text("Earlier").tag(BatchClockSheetModel.Direction.earlier)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 160)

            shiftField(titles.days, value: $days, limit: BatchClockCorrection.maxShiftSeconds / 86_400 + 1)
            shiftField(titles.hours, value: $hours, limit: BatchClockCorrection.maxShiftSeconds / 3_600 + 1)
            shiftField(titles.minutes, value: $minutes, limit: BatchClockCorrection.maxShiftSeconds / 60 + 1)
            shiftField(titles.seconds, value: $seconds, limit: BatchClockCorrection.maxShiftSeconds)
        }
    }

    private func shiftField(_ title: LocalizedStringKey, value: Binding<Int>, limit: Int) -> some View {
        HStack(spacing: 4) {
            TextField(title, value: value, format: .number)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 84)
            Stepper(title, value: value, in: 0...limit)
                .labelsHidden()
            Text(title)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .fixedSize()
        }
    }
}

/// A searchable multi-select list with a count beside each name.
private struct BatchClockFilterList: View {
    let title: LocalizedStringKey
    let searchPrompt: LocalizedStringKey
    let choices: [BatchClockSheetModel.FilterChoice]
    @Binding var search: String
    @Binding var selection: Set<String>

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            TextField(searchPrompt, text: $search)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
            List(choices, selection: $selection) { choice in
                HStack(spacing: 8) {
                    Text(verbatim: choice.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(choice.title)
                    Spacer(minLength: 4)
                    Text(choice.itemCount.formatted())
                        .monospacedDigit()
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                }
            }
            .listStyle(.bordered)
            .frame(height: 110)
            .accessibilityLabel(Text(title))
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private extension View {
    /// A row that moves to another folder is tinted so it stands out in a long list.
    func rowTint(for row: BatchClockPreviewRow) -> some View {
        background(row.movesToAnotherFolder ? DesignTokens.ColorSystem.accentAction.opacity(0.14) : Color.clear)
    }
}
