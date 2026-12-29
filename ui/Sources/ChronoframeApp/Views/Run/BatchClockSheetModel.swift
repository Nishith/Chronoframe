#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Combine
import Foundation

/// Selection, debounce and off-main preview state for the Fix Camera Clock
/// sheet (BCL C-05), testable without SwiftUI.
///
/// The preview is the planner's own `BatchClockPlanner.preview`, computed off the
/// main actor after a short pause whenever the correction or the selection
/// changes. Apply hands the store that exact preview, so what the sheet showed
/// is what gets saved. The model never reads or writes a source file; Live Photo
/// partners are looked up once, before the first preview.
@MainActor
final class BatchClockSheetModel: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case shift
        case setDate

        var id: String { rawValue }
    }

    enum Direction: String, CaseIterable, Identifiable {
        case later
        case earlier

        var id: String { rawValue }
    }

    /// One row of a Folder or Camera list.
    struct FilterChoice: Identifiable, Equatable {
        let id: String
        let title: String
        let itemCount: Int
    }

    /// How the sheet hands a preview to the store, and reads why that failed.
    struct Applier {
        var apply: @MainActor (BatchClockPreview, BatchClockCorrection) async -> BatchClockApplyResult?
        var failureMessage: @MainActor () -> String?

        static func store(_ store: PreviewReviewStore) -> Applier {
            Applier(
                apply: { preview, correction in await store.applyBatch(preview, correction: correction) },
                failureMessage: { store.batchMessage }
            )
        }
    }

    typealias PartnerLoader = @Sendable ([String]) async -> [String: [String]]
    /// What the partner lookup can read: the preview's source folder opened for it, no scope needed
    /// (a Photos import's staging folder, or a folder the app can read anyway), or no access at all.
    enum SourceAccess {
        case notNeeded
        case opened(SecurityScopedFolderAccess)
        case unavailable
    }

    typealias ScopeOpener = @MainActor () async -> SourceAccess
    typealias PreviewComputer = @Sendable (
        [PreviewReviewItem], BatchClockSelection, BatchClockCorrection, [String: [String]], BatchClockContext
    ) -> BatchClockPreview

    static let defaultPartnerLoader: PartnerLoader = { paths in
        await Task.detached(priority: .userInitiated) {
            await BatchClockUnits.partners(for: paths)
        }.value
    }

    static let defaultPreviewComputer: PreviewComputer = { items, selection, correction, partners, context in
        BatchClockPlanner.preview(
            items: items, selection: selection, correction: correction, partners: partners, context: context
        )
    }

    // MARK: Correction

    @Published var mode: Mode = .shift { didSet { inputsChanged() } }
    @Published var direction: Direction = .later { didSet { inputsChanged() } }
    @Published var days = 0 { didSet { shiftFieldChanged() } }
    @Published var hours = 0 { didSet { shiftFieldChanged() } }
    @Published var minutes = 0 { didSet { shiftFieldChanged() } }
    @Published var seconds = 0 { didSet { shiftFieldChanged() } }
    @Published var setDate: Date { didSet { inputsChanged() } }
    /// True while the typed shift was larger than a correction can be, and the
    /// fields were set to the largest one.
    @Published private(set) var shiftWasClamped = false

    // MARK: Which files

    @Published var selectedFolders: Set<String> = [] { didSet { inputsChanged() } }
    @Published var selectedCameras: Set<String> = [] { didSet { inputsChanged() } }
    @Published var firstDay: Date? = nil { didSet { inputsChanged() } }
    @Published var lastDay: Date? = nil { didSet { inputsChanged() } }
    @Published var folderSearch = ""
    @Published var cameraSearch = ""
    @Published private(set) var folderChoices: [FilterChoice] = []
    @Published private(set) var cameraChoices: [FilterChoice] = []
    /// The earliest and latest current dates in the preview, for the day pickers.
    @Published private(set) var dayBounds: ClosedRange<Date>?

    // MARK: Preview

    @Published private(set) var preview: BatchClockPreview?
    @Published private(set) var visibleRows: [BatchClockPreviewRow] = []
    @Published var onlyItemsThatMove = false { didSet { refreshVisibleRows() } }
    @Published private(set) var isPreparing = false
    @Published private(set) var isComputing = false
    /// Why the sheet cannot build a preview at all (the source folder cannot be
    /// opened, so pairs cannot be found); nil when it can.
    @Published private(set) var blockedMessage: String?

    // MARK: Apply

    @Published private(set) var isApplying = false
    @Published private(set) var applyMessage: String?
    /// Set once the store saved the batch; the sheet closes when it appears.
    @Published private(set) var appliedResult: BatchClockApplyResult?

    private let items: [PreviewReviewItem]
    private let context: BatchClockContext
    private let applier: Applier
    private let loadPartners: PartnerLoader
    private let openSourceScope: ScopeOpener
    private let computePreview: PreviewComputer
    private let calendar: Calendar
    private let debounce: Duration

    private var partners: [String: [String]] = [:]
    private var isPrepared = false
    private var isNormalizing = false
    private var generation = 0
    private var computeTask: Task<Void, Never>?

    init(
        items: [PreviewReviewItem],
        context: BatchClockContext,
        applier: Applier,
        loadPartners: @escaping PartnerLoader = BatchClockSheetModel.defaultPartnerLoader,
        openSourceScope: @escaping ScopeOpener = { .notNeeded },
        computePreview: @escaping PreviewComputer = BatchClockSheetModel.defaultPreviewComputer,
        calendar: Calendar = .current,
        debounce: Duration = .milliseconds(300)
    ) {
        self.items = items
        self.context = context
        self.applier = applier
        self.loadPartners = loadPartners
        self.openSourceScope = openSourceScope
        self.computePreview = computePreview
        self.calendar = calendar
        self.debounce = debounce
        self.setDate = items.compactMap(\.resolvedDate).min() ?? Date()
    }

    // MARK: Derived values

    var selection: BatchClockSelection {
        BatchClockSelection(
            folders: selectedFolders,
            cameraModels: selectedCameras,
            firstDay: firstDay.map(dayString(from:)),
            lastDay: lastDay.map(dayString(from:))
        )
    }

    /// No filter chosen: the correction covers everything in the preview.
    var isEverythingSelected: Bool { selection.isEmpty }

    var correction: BatchClockCorrection {
        switch mode {
        case .shift:
            let total = clampedShiftSeconds
            return .shift(seconds: direction == .earlier ? -total : total)
        case .setDate:
            let parts = calendar.dateComponents([.year, .month, .day], from: setDate)
            return .assignDay(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
        }
    }

    var changeCount: Int { preview?.changeCount ?? 0 }

    var canApply: Bool {
        isPrepared && !isComputing && !isApplying && changeCount > 0
    }

    var summaryLine: String? {
        guard let preview else { return nil }
        return BatchClockCopy.summaryLine(
            selected: preview.selectedCount,
            partners: preview.partnerCount,
            changing: preview.changeCount,
            moving: preview.movingCount
        )
    }

    var visibleFolderChoices: [FilterChoice] { Self.filter(folderChoices, matching: folderSearch) }
    var visibleCameraChoices: [FilterChoice] { Self.filter(cameraChoices, matching: cameraSearch) }

    // MARK: Lifecycle

    /// Reads the choices, looks up the partners, then computes the first
    /// preview. Safe to call more than once.
    func prepare() async {
        guard !isPrepared, !isPreparing else { return }
        isPreparing = true
        isComputing = true
        let items = items
        let sourceRoot = context.sourceRoot
        let sourceFolders = context.sourceFolders

        let choices = await Self.filterChoices(items: items, sourceRoot: sourceRoot, sourceFolders: sourceFolders)
        folderChoices = choices.folders.map { FilterChoice(id: $0.id, title: $0.title, itemCount: $0.itemCount) }
        cameraChoices = choices.cameras.map {
            FilterChoice(
                id: $0.id,
                title: $0.id == BatchClockSelection.unknownCamera ? BatchClockCopy.unknownCamera : $0.title,
                itemCount: $0.itemCount
            )
        }
        // The day filters compare the day each file is filed under (its own
        // offset, else UTC), so their defaults are the first and last of those
        // days, as dates in the calendar the pickers use.
        let namingRules = context.namingRules
        let days = items.compactMap { item -> String? in
            guard let date = item.resolvedDate, !DateClassification.isUnknown(date) else { return nil }
            return DateClassification.bucket(
                for: date,
                timeZoneOffsetSeconds: item.bucketTimeZoneOffsetSeconds,
                namingRules: namingRules
            )
        }
        if let first = days.min().flatMap(pickerDate(forDay:)),
           let last = days.max().flatMap(pickerDate(forDay:)) {
            dayBounds = first...last
        }

        // Pairs travel together, so they are known before any preview is built.
        // Reading pair metadata needs the source folder open in the sandbox.
        // Without that access the pairs would be missed and could be split, so
        // the batch is blocked instead.
        let access = await openSourceScope()
        if case .unavailable = access {
            blockedMessage = BatchClockCopy.sourceUnavailable
            isPreparing = false
            isComputing = false
            return
        }
        partners = await loadPartners(items.map(\.sourcePath))
        if case let .opened(scope) = access { scope.close() }

        isPrepared = true
        isPreparing = false
        scheduleRecompute(debounced: false)
        await waitUntilIdle()
    }

    /// Returns once no recompute is pending or running.
    func waitUntilIdle() async {
        while let task = computeTask {
            await task.value
        }
    }

    // MARK: Apply

    /// Hands the store the preview as it stands. nil keeps the sheet open with
    /// `applyMessage` saying why; nothing was changed.
    func apply() async -> BatchClockApplyResult? {
        guard canApply, let preview else { return nil }
        isApplying = true
        applyMessage = nil
        let result = await applier.apply(preview, correction)
        isApplying = false
        if let result {
            appliedResult = result
        } else {
            applyMessage = applier.failureMessage() ?? BatchClockCopy.applyFailed
        }
        return result
    }

    // MARK: Row text

    /// The sheet shows the day each file buckets into, so dates read in the
    /// row's own offset (UTC when it has none), the same zone the folders use.
    func dateNowText(for row: BatchClockPreviewRow, locale: Locale = .current) -> String {
        dateText(row.oldDate, offset: row.bucketTimeZoneOffsetSeconds, locale: locale)
    }

    func newDateText(for row: BatchClockPreviewRow, locale: Locale = .current) -> String {
        if case let .skipped(reason) = row.outcome {
            return BatchClockCopy.skipReasonTitle(reason)
        }
        return dateText(row.newDate, offset: row.bucketTimeZoneOffsetSeconds, locale: locale)
    }

    func folderNowText(for row: BatchClockPreviewRow) -> String { folderText(row.oldFolder) }

    func newFolderText(for row: BatchClockPreviewRow) -> String {
        if case .skipped = row.outcome { return "" }
        return folderText(row.newFolder)
    }

    func partnerLabel(for row: BatchClockPreviewRow) -> String? {
        row.pairedWith.map { BatchClockCopy.pairedWith(URL(fileURLWithPath: $0).lastPathComponent) }
    }

    func accessibilityLabel(for row: BatchClockPreviewRow, locale: Locale = .current) -> String {
        var label: String
        if case let .skipped(reason) = row.outcome {
            label = BatchClockCopy.skippedRowAccessibilityLabel(
                file: row.fileName, reason: BatchClockCopy.skipReasonTitle(reason)
            )
        } else {
            label = BatchClockCopy.rowAccessibilityLabel(
                file: row.fileName,
                dateNow: dateNowText(for: row, locale: locale),
                folderNow: folderNowText(for: row),
                newDate: newDateText(for: row, locale: locale),
                newFolder: newFolderText(for: row)
            )
        }
        if let partner = row.pairedWith {
            label = BatchClockCopy.partnerAccessibilityLabel(
                label, partnerFileName: URL(fileURLWithPath: partner).lastPathComponent
            )
        }
        if row.movesToAnotherFolder {
            label = BatchClockCopy.movesAccessibilityLabel(label)
        }
        return label
    }

    // MARK: Private

    private func dateText(_ date: Date?, offset: Int?, locale: Locale) -> String {
        guard let date else { return "" }
        return PreviewReviewDateText.string(
            for: date,
            source: .photoMetadata,
            bucketTimeZoneOffsetSeconds: offset,
            includesTime: true,
            locale: locale
        )
    }

    /// Folders are shown below the destination, where the files will sit.
    private func folderText(_ folder: String?) -> String {
        guard let folder else { return "" }
        let root = context.destinationRoot.hasSuffix("/") ? String(context.destinationRoot.dropLast()) : context.destinationRoot
        if folder == root {
            return URL(fileURLWithPath: root).lastPathComponent
        }
        if folder.hasPrefix(root + "/") {
            return String(folder.dropFirst(root.count + 1))
        }
        return folder
    }

    /// Noon of a "yyyy-MM-dd" day in the pickers' calendar, so `dayString(from:)` gives the day back.
    private func pickerDate(forDay day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    private func dayString(from date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func filter(_ choices: [FilterChoice], matching search: String) -> [FilterChoice] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return choices }
        return choices.filter {
            $0.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    // The fields can hold anything typed; these caps only keep the sum from overflowing.
    private var uncappedShiftSeconds: Int {
        min(max(days, 0), 1_000_000) * 86_400
            + min(max(hours, 0), 100_000_000) * 3_600
            + min(max(minutes, 0), 1_000_000_000) * 60
            + min(max(seconds, 0), 100_000_000_000)
    }

    private var clampedShiftSeconds: Int {
        min(uncappedShiftSeconds, BatchClockCorrection.maxShiftSeconds)
    }

    private func shiftFieldChanged() {
        guard !isNormalizing else { return }
        isNormalizing = true
        defer { isNormalizing = false }
        if days < 0 { days = 0 }
        if hours < 0 { hours = 0 }
        if minutes < 0 { minutes = 0 }
        if seconds < 0 { seconds = 0 }
        if uncappedShiftSeconds > BatchClockCorrection.maxShiftSeconds {
            let largest = BatchClockCorrection.maxShiftSeconds
            days = largest / 86_400
            hours = (largest % 86_400) / 3_600
            minutes = (largest % 3_600) / 60
            seconds = largest % 60
            shiftWasClamped = true
        } else {
            shiftWasClamped = false
        }
        inputsChanged()
    }

    private func inputsChanged() {
        applyMessage = nil
        guard isPrepared else { return }
        scheduleRecompute(debounced: true)
    }

    private func scheduleRecompute(debounced: Bool) {
        generation += 1
        let current = generation
        isComputing = true
        computeTask?.cancel()

        let items = items
        let selection = selection
        let correction = correction
        let partners = partners
        let context = context
        let computePreview = computePreview
        let delay = debounce

        computeTask = Task { [weak self] in
            if debounced {
                try? await Task.sleep(for: delay)
                if Task.isCancelled { return }
            }
            let result = await Self.computePreviewOffMain(
                computePreview, items: items, selection: selection, correction: correction,
                partners: partners, context: context
            )
            guard let self, !Task.isCancelled, self.generation == current else { return }
            self.preview = result
            self.refreshVisibleRows()
            self.isComputing = false
            self.computeTask = nil
        }
    }

    // The detached hops live in `nonisolated static` helpers. Awaiting a nested
    // `Task.detached().value` directly from a `@MainActor` frame trips the Swift
    // task allocator's LIFO check (see `PreviewReviewStore.persistOverride`);
    // hopping off the actor first avoids it.

    private nonisolated static func filterChoices(
        items: [PreviewReviewItem],
        sourceRoot: String,
        sourceFolders: [String]
    ) async -> (folders: [BatchClockChoice], cameras: [BatchClockChoice]) {
        await Task.detached(priority: .userInitiated) {
            (
                folders: BatchClockPlanner.choices(
                    forFoldersIn: items, sourceRoot: sourceRoot, chosenFolders: sourceFolders
                ),
                cameras: BatchClockPlanner.choices(forCamerasIn: items)
            )
        }.value
    }

    private nonisolated static func computePreviewOffMain(
        _ computePreview: @escaping PreviewComputer,
        items: [PreviewReviewItem],
        selection: BatchClockSelection,
        correction: BatchClockCorrection,
        partners: [String: [String]],
        context: BatchClockContext
    ) async -> BatchClockPreview {
        await Task.detached(priority: .userInitiated) {
            computePreview(items, selection, correction, partners, context)
        }.value
    }

    private func refreshVisibleRows() {
        guard let preview else {
            visibleRows = []
            return
        }
        visibleRows = onlyItemsThatMove ? preview.rows.filter(\.movesToAnotherFolder) : preview.rows
    }
}
