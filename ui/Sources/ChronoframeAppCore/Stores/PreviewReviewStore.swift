#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import Combine

public enum PreviewReviewFilter: String, CaseIterable, Identifiable, Sendable {
    case needsAttention
    case unknownDate
    case lowConfidenceDate
    case conflictingDates
    case duplicates
    case collisions
    case ready
    case all

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .needsAttention:
            return CoreL10n.text("Needs Attention")
        case .unknownDate:
            return CoreL10n.text("Unknown Date")
        case .lowConfidenceDate:
            return CoreL10n.text("Low Confidence")
        case .conflictingDates:
            return CoreL10n.text("Conflicting Dates")
        case .duplicates:
            return CoreL10n.text("Duplicates")
        case .collisions:
            return CoreL10n.text("Skipped")
        case .ready:
            return CoreL10n.text("Ready")
        case .all:
            return CoreL10n.text("All")
        }
    }
}

public struct BatchClockApplyResult: Equatable, Sendable {
    public let batch: ReviewOverrideBatchRecord
    public let applied: Int
}

/// What the last camera-clock apply, undo or redo did. The Review panel turns it
/// into a sentence until the preview is rebuilt.
public enum BatchClockNotice: Equatable, Sendable {
    case applied(count: Int)
    case undone(ReviewOverrideBatchUndoResult)
}

@MainActor
public final class PreviewReviewStore: ObservableObject {
    @Published public private(set) var items: [PreviewReviewItem] = []
    @Published public private(set) var artifactPath: String?
    @Published public private(set) var destinationRoot: String?
    /// The source folder and folder structure the loaded preview was planned
    /// with; nil when the caller did not say. A camera-clock correction must
    /// preview folders with these, not with whatever Setup shows now.
    @Published public private(set) var sourceRoot: String?
    /// The folders and files behind a staged `sourceRoot`; empty for a plain folder.
    public private(set) var sourceFolders: [String] = []
    @Published public private(set) var folderStructure: FolderStructure?
    @Published public private(set) var isLoading = false
    @Published public private(set) var isStale = false
    /// True when saved dates changed in a way the loaded rows could not follow
    /// (an undo after a rebuild or a relaunch), so the rows may show dates that
    /// are no longer saved. No correction or row edit is accepted until a
    /// rebuilt preview is loaded (INV-36).
    @Published public private(set) var rowsAreOutOfDate = false
    @Published public private(set) var errorMessage: String?
    @Published public var filter: PreviewReviewFilter = .needsAttention
    /// The newest camera-clock batch not yet undone, for this destination.
    @Published public private(set) var lastBatch: ReviewOverrideBatchRecord?
    /// Set by the store so the panel's buttons and Edit > Undo/Redo report alike.
    @Published public private(set) var batchNotice: BatchClockNotice?
    /// A plain sentence about the last batch action that did not go through.
    @Published public private(set) var batchMessage: String?
    /// True while a camera-clock write (apply, undo, redo or the ledger read)
    /// is queued or running. The Undo Last Batch button waits on it.
    public var isBatchWorkPending: Bool { pendingBatchWorkCount > 0 }
    @Published private var pendingBatchWorkCount = 0
    /// Batches an Undo Last Batch call is already working on.
    private var undoingBatchIDs: Set<UUID> = []

    /// Undo target for Preview Triage edits. Bound from the view's
    /// `@Environment(\.undoManager)` so capture-date and event corrections are
    /// reversible with ⌘Z. Weak: the manager is owned by the responder chain.
    public weak var undoManager: UndoManager?

    /// Serializes ReviewOverride database writes. Undo/redo can fire writes
    /// back-to-back; opening two `OrganizerDatabase` connections on the same
    /// file concurrently corrupts the heap, so every write chains after the
    /// previous one completes.
    private var persistQueue: Task<Void, Never>?

    /// What the store keeps in memory about an applied batch so a later undo can
    /// put the loaded items back without reading the preview file again.
    private struct LocalBatchState {
        var createdAt: Date
        var artifactPath: String?
        var snapshots: [String: PreviewReviewItem]
        var written: [String: (date: Date, offset: Int?)]
    }

    /// What the loaded artifact file looked like when it was read. An edit or a
    /// camera-clock batch writes overrides to the database, never to the
    /// artifact, so only a rebuild changes this.
    private struct ArtifactStamp: Equatable, Sendable {
        var modified: Date?
        var size: Int?
    }
    private var loadedArtifactStamp: ArtifactStamp?

    private nonisolated static let retainedBatchCount = 20
    private var localBatchStates: [UUID: LocalBatchState] = [:]

    /// The UndoManager target of one batch's Undo and Redo steps, so undoing the
    /// batch another way can remove exactly those steps.
    private final class BatchUndoTarget {}
    private var batchUndoTargets: [UUID: BatchUndoTarget] = [:]
    /// Monotonic session identifier rotated whenever the loaded preview resets
    /// or reloads so stale UndoManager closures can never act on a newer preview
    /// or write into another destination's database (CF-29).
    private var undoSessionID = UUID()
    /// Number of review override / batch database writes currently in flight.
    /// `isStale` is flipped synchronously before each write starts and only
    /// reverts on failure if no other stale state was confirmed (CF-30).
    private var pendingWriteCount = 0
    private var confirmedStale = false

    public var hasPendingWrites: Bool { pendingWriteCount > 0 }

    /// Marks the currently loaded preview stale (e.g. when Settings layout or
    /// Smart Events change after a preview completed).
    public func markStale() {
        confirmedStale = true
        isStale = true
    }

    /// Also drops the Edit menu steps: they hold dates taken from these rows.
    private func markRowsOutOfDate() {
        rowsAreOutOfDate = true
        markStale()
        clearUndoHistory()
    }

    private func beginPendingWrite() {
        pendingWriteCount += 1
        isStale = true
    }

    private func endPendingWrite(succeeded: Bool) {
        pendingWriteCount = max(0, pendingWriteCount - 1)
        if succeeded {
            confirmedStale = true
            isStale = true
        } else if pendingWriteCount == 0 && !confirmedStale {
            isStale = false
        }
    }

    private func clearUndoHistory() {
        undoSessionID = UUID()
        undoManager?.removeAllActions(withTarget: self)
        for target in batchUndoTargets.values {
            undoManager?.removeAllActions(withTarget: target)
        }
        batchUndoTargets = [:]
    }

    private var makeDestinationScope: @MainActor @Sendable (String) -> SecurityScopedFolderAccess?

    public init(
        makeDestinationScope: @escaping @MainActor @Sendable (String) -> SecurityScopedFolderAccess? = { _ in nil }
    ) {
        self.makeDestinationScope = makeDestinationScope
    }

    public func setDestinationScopeProvider(
        _ makeDestinationScope: @escaping @MainActor @Sendable (String) -> SecurityScopedFolderAccess?
    ) {
        self.makeDestinationScope = makeDestinationScope
    }

    public var summary: PreviewReviewSummary {
        PreviewReviewSummary(items: items)
    }

    public var filteredItems: [PreviewReviewItem] {
        switch filter {
        case .needsAttention:
            return items.filter(\.needsAttention)
        case .unknownDate:
            return items.filter { $0.issues.contains(.unknownDate) }
        case .lowConfidenceDate:
            return items.filter { $0.issues.contains(.lowConfidenceDate) }
        case .conflictingDates:
            return items.filter { $0.issues.contains(.conflictingDates) }
        case .duplicates:
            return items.filter { $0.status == .duplicate }
        case .collisions:
            return items.filter { $0.status == .alreadyInDestination }
        case .ready:
            return items.filter { $0.status == .ready }
        case .all:
            return items
        }
    }

    public func reset() {
        clearUndoHistory()
        items = []
        artifactPath = nil
        destinationRoot = nil
        sourceRoot = nil
        sourceFolders = []
        folderStructure = nil
        isLoading = false
        confirmedStale = false
        isStale = false
        rowsAreOutOfDate = false
        errorMessage = nil
        lastBatch = nil
        batchNotice = nil
        batchMessage = nil
        localBatchStates = [:]
        loadedArtifactStamp = nil
    }

    public func load(
        artifactPath: String?,
        destinationRoot: String?,
        sourceRoot: String? = nil,
        folderStructure: FolderStructure? = nil,
        sourceFolders: [String] = []
    ) async {
        guard let artifactPath, !artifactPath.isEmpty else {
            reset()
            return
        }
        self.sourceRoot = sourceRoot
        self.sourceFolders = sourceFolders
        self.folderStructure = folderStructure

        // Phase 1: when the user edits a preview item and clicks Save,
        // the preview is rebuilt to the SAME artifact path (same dry-run
        // CSV name when parameters are unchanged). `isStale` is the
        // signal that the on-disk artifact has fresh content even though
        // the path didn't change. Without this guard, the short-circuit
        // skips the reload and the UI keeps showing pre-edit items.
        guard artifactPath != self.artifactPath || isStale else {
            self.destinationRoot = destinationRoot
            return
        }

        // The Run view calls `load` every time it appears. A stale preview whose
        // artifact has not been rewritten is still the pre-edit plan: reloading
        // it would show the dates from before a camera-clock batch and open the
        // copy gate (INV-36). Only a rebuilt artifact lifts the stale state.
        let stamp = await Self.artifactStamp(at: artifactPath)
        if artifactPath == self.artifactPath, isStale, stamp == loadedArtifactStamp {
            self.destinationRoot = destinationRoot
            return
        }

        clearUndoHistory()
        isLoading = true
        confirmedStale = false
        isStale = false
        rowsAreOutOfDate = false
        errorMessage = nil
        batchNotice = nil
        // A rebuilt preview replaces the items the snapshots were taken from.
        localBatchStates = [:]

        loadedArtifactStamp = stamp
        do {
            let loadedItems = try await Self.decodeItems(at: artifactPath)
            self.items = loadedItems
            self.artifactPath = artifactPath
            self.destinationRoot = destinationRoot
            if loadedItems.contains(where: \.needsAttention) {
                filter = .needsAttention
            } else {
                filter = .all
            }
        } catch {
            self.items = []
            self.artifactPath = artifactPath
            self.destinationRoot = destinationRoot
            self.errorMessage = UserFacingErrorMessage.message(for: error, context: .run)
        }

        isLoading = false
        await refreshLastBatch()
    }

    /// The row's Save button. `pickedDay` is the date picker's value (midnight UTC of
    /// the chosen day, see `ReviewDateDay`). On a row whose date was kept (Keep This
    /// Date) and whose picked day is unchanged, no date override is written, so naming
    /// an event never replaces the kept date (or its bucket offset). Every other Save
    /// writes the picked day, as before: it confirms a low-confidence date and keeps an
    /// earlier entered date when only the event name changes.
    public func saveRowEdit(
        for item: PreviewReviewItem,
        pickedDay: Date,
        eventName: String?
    ) async {
        guard let current = await rowAfterBatchWrites(for: item) else { return }
        let shownDay = current.resolvedDate.map {
            ReviewDateDay.utcMidnight(
                of: $0,
                source: current.dateSource,
                bucketTimeZoneOffsetSeconds: current.bucketTimeZoneOffsetSeconds
            )
        }
        let pickedDate = ReviewDateDay.utcMidnight(of: pickedDay, in: TimeZone(secondsFromGMT: 0)!)
        let sameDay = shownDay == pickedDate
        let captureDate: Date?
        if current.dateConflictAccepted == true && sameDay {
            captureDate = nil
        } else if sameDay, current.dateSource == .userOverride {
            // A corrected date (camera-clock batch) keeps its time, and so its offset.
            captureDate = current.resolvedDate
        } else {
            captureDate = pickedDate
        }
        // The Event field is pre-filled with the suggestion. Left as it is, the
        // suggestion has not been accepted (Accept Event does that).
        let holdsUnacceptedSuggestion = current.acceptedEventName == nil
            && ReviewOverride.normalizedEventName(eventName)
                == ReviewOverride.normalizedEventName(current.eventSuggestion?.suggestedName)
        await saveOverride(for: current, captureDate: captureDate, eventName: holdsUnacceptedSuggestion ? nil : eventName)
    }

    public func saveOverride(
        for item: PreviewReviewItem,
        captureDate: Date?,
        eventName: String?,
        actionName: String = "Edit Review Item"
    ) async {
        guard await rowAfterBatchWrites(for: item) != nil else { return }
        guard let identityRawValue = item.identityRawValue,
              let identity = FileIdentity(rawValue: identityRawValue),
              let destinationRoot else {
            errorMessage = CoreL10n.text("Chronoframe needs a readable preview item before it can save that correction.")
            return
        }

        // Snapshot the pre-edit item from the *live* array (not the passed-in
        // `item`) so Undo reverts to exactly what was on screen at edit time.
        let previous = items.first(where: { $0.sourcePath == item.sourcePath })
        // A corrected date saved again unchanged (an accepted event name, or Save
        // without a new date) keeps the offset it buckets under, so the photo
        // stays in the day folder it is in now. An entered date has none.
        let keptOffset: Int? = {
            guard let previous, previous.dateSource == .userOverride,
                  let captureDate, let currentDate = previous.resolvedDate,
                  abs(captureDate.timeIntervalSince(currentDate)) < 0.5 else {
                return nil
            }
            return previous.bucketTimeZoneOffsetSeconds
        }()

        let override = ReviewOverride(
            identity: identity,
            sourcePath: item.sourcePath,
            captureDate: captureDate,
            dateIsItemSpecific: {
                if let alternative = previous?.alternativeDate, alternative.source == .takeoutMetadata,
                   let captureDate,
                   ReviewDateDay.utcMidnight(of: alternative.date, source: .takeoutMetadata)
                    == ReviewDateDay.utcMidnight(of: captureDate, source: .takeoutMetadata) {
                    return true
                }
                return previous?.dateSource == .userOverride && captureDate == previous?.resolvedDate
                    && previous?.dateIsItemSpecific == true
            }(),
            eventName: eventName,
            // A kept date survives an event-name edit (nil captureDate); an entered date replaces it.
            dateConflictAccepted: captureDate == nil && previous?.dateConflictAccepted == true,
            dateConflictAcceptedSource: previous?.dateConflictAcceptedSource,
            bucketTimeZoneOffsetSeconds: keptOffset
        )

        beginPendingWrite()
        if let error = await enqueuePersist(override, destinationRoot: destinationRoot).value {
            endPendingWrite(succeeded: false)
            errorMessage = UserFacingErrorMessage.message(for: error, context: .run)
            return
        }
        updateLocalItem(item.sourcePath) { current in
            current.resolvedDate = captureDate ?? current.resolvedDate
            if captureDate != nil {
                current.dateSource = .userOverride
                current.dateConfidence = .high
                current.issues.removeAll {
                    $0 == .unknownDate || $0 == .lowConfidenceDate || $0 == .conflictingDates
                }
                current.alternativeDate = nil
                current.dateConflictAccepted = nil
                current.dateConflictAcceptedSource = nil
                current.bucketTimeZoneOffsetSeconds = keptOffset
                current.dateIsItemSpecific = override.dateIsItemSpecific
            }
            current.acceptedEventName = ReviewOverride.normalizedEventName(eventName)
        }
        endPendingWrite(succeeded: true)
        errorMessage = nil
        if let previous {
            registerUndo(restoring: previous, actionName: actionName)
        }
    }

    /// Accepts the chosen date on a row flagged with conflicting dates. Only
    /// the warning is cleared: the date, its source, and the planned
    /// destination stay as they are.
    public func keepCurrentDate(for item: PreviewReviewItem) async {
        guard let previous = await rowAfterBatchWrites(for: item),
              previous.issues.contains(.conflictingDates) else {
            return
        }
        guard let identityRawValue = previous.identityRawValue,
              let identity = FileIdentity(rawValue: identityRawValue),
              let destinationRoot else {
            errorMessage = CoreL10n.text("Chronoframe needs a readable preview item before it can save that correction.")
            return
        }

        let override = ReviewOverride(
            identity: identity,
            sourcePath: previous.sourcePath,
            captureDate: previous.dateSource == .userOverride ? previous.resolvedDate : nil,
            dateIsItemSpecific: previous.dateIsItemSpecific == true,
            eventName: previous.acceptedEventName,
            dateConflictAccepted: true,
            // The alternative being kept against, so a later offer from another source still shows.
            dateConflictAcceptedSource: previous.alternativeDate?.source,
            bucketTimeZoneOffsetSeconds: previous.dateSource == .userOverride ? previous.bucketTimeZoneOffsetSeconds : nil
        )
        beginPendingWrite()
        if let error = await enqueuePersist(override, destinationRoot: destinationRoot).value {
            endPendingWrite(succeeded: false)
            errorMessage = UserFacingErrorMessage.message(for: error, context: .run)
            return
        }
        updateLocalItem(previous.sourcePath) { current in
            current.issues.removeAll { $0 == .conflictingDates }
            current.alternativeDate = nil
            current.dateConflictAccepted = true
            current.dateConflictAcceptedSource = previous.alternativeDate?.source
        }
        endPendingWrite(succeeded: true)
        errorMessage = nil
        registerUndo(restoring: previous, actionName: CoreL10n.text("Keep This Date"))
    }

    public func acceptSuggestion(for item: PreviewReviewItem) async {
        guard let current = await rowAfterBatchWrites(for: item),
              let suggestedName = current.eventSuggestion?.suggestedName else {
            return
        }
        await saveOverride(
            for: current,
            captureDate: current.dateSource == .userOverride ? current.resolvedDate : nil,
            eventName: suggestedName,
            actionName: CoreL10n.text("Accept Event Name")
        )
    }

    /// Where every row edit starts. Waits for queued camera-clock writes, so the
    /// edit is made from the row as it is saved and not as it was before them,
    /// then returns that row. Nil when no edit may be made: the rows are out of
    /// date, or another preview was loaded during the wait.
    private func rowAfterBatchWrites(for item: PreviewReviewItem) async -> PreviewReviewItem? {
        let artifact = artifactPath
        let destination = destinationRoot
        while isBatchWorkPending {
            await drainPendingPersists()
        }
        guard !rowsAreOutOfDate, artifact == artifactPath, destination == destinationRoot else { return nil }
        return items.first(where: { $0.sourcePath == item.sourcePath }) ?? item
    }

    // MARK: - Undo / Redo

    /// Registers an Undo that restores `snapshot` — a complete pre-edit item.
    /// On execution it re-captures the *current* live item as the Redo target,
    /// so undo and redo always move between real states even if unrelated edits
    /// happened in between. We restore whole-item snapshots rather than
    /// re-running `saveOverride`'s forward transform because that transform is
    /// lossy (it strips `.unknownDate`/`.lowConfidenceDate` issues) and cannot
    /// reconstruct the prior state.
    private func registerUndo(restoring snapshot: PreviewReviewItem, actionName: String) {
        guard let undoManager else { return }
        let expectedSessionID = undoSessionID
        let expectedDestinationRoot = destinationRoot
        undoManager.registerUndo(withTarget: self) { target in
            // `undo()`/`redo()` are dispatched on the main thread, so the
            // MainActor-isolated store is safe to touch synchronously here.
            MainActor.assumeIsolated {
                guard target.undoSessionID == expectedSessionID,
                      target.destinationRoot == expectedDestinationRoot else {
                    return
                }
                target.applyRestore(snapshot, actionName: actionName)
            }
        }
        undoManager.setActionName(CoreL10n.text(String.LocalizationValue(actionName)))
    }

    /// Restores a previously-captured item snapshot, registers the inverse for
    /// Redo, and re-persists the matching override. Internal so store-level
    /// tests can drive a deterministic round-trip without the responder chain.
    func applyRestore(_ snapshot: PreviewReviewItem, actionName: String) {
        let current = items.first(where: { $0.sourcePath == snapshot.sourcePath })
        updateLocalItem(snapshot.sourcePath) { $0 = snapshot }
        confirmedStale = true
        isStale = true
        errorMessage = nil
        persistOverrideInBackground(for: snapshot)
        if let current {
            registerUndo(restoring: current, actionName: actionName)
        }
    }

    /// Re-persists the override implied by a restored item. The user-visible
    /// revert (the in-memory item swap) already happened synchronously in
    /// `applyRestore`; the database write trails it best-effort on the shared
    /// serialized queue.
    private func persistOverrideInBackground(for item: PreviewReviewItem) {
        guard let identityRawValue = item.identityRawValue,
              let identity = FileIdentity(rawValue: identityRawValue),
              let destinationRoot else {
            return
        }
        let override = ReviewOverride(
            identity: identity,
            sourcePath: item.sourcePath,
            captureDate: item.dateSource == .userOverride ? item.resolvedDate : nil,
            dateIsItemSpecific: item.dateIsItemSpecific == true,
            eventName: item.acceptedEventName,
            dateConflictAccepted: item.dateConflictAccepted == true,
            dateConflictAcceptedSource: item.dateConflictAcceptedSource,
            bucketTimeZoneOffsetSeconds: item.dateSource == .userOverride ? item.bucketTimeZoneOffsetSeconds : nil
        )
        let task = enqueuePersist(override, destinationRoot: destinationRoot)
        Task {
            if let error = await task.value {
                errorMessage = UserFacingErrorMessage.message(for: error, context: .run)
            }
        }
    }

    /// Appends a database write to the serialized `persistQueue` and returns a
    /// handle resolving to its error (or `nil` on success). Each write waits for
    /// the previous one so connections never overlap.
    @discardableResult
    private func enqueuePersist(
        _ override: ReviewOverride,
        destinationRoot: String
    ) -> Task<Error?, Never> {
        let previous = persistQueue
        let work = Task { @MainActor () -> Error? in
            await previous?.value
            do {
                try await self.persistOverride(override, destinationRoot: destinationRoot)
                return nil
            } catch {
                return error
            }
        }
        persistQueue = Task { @MainActor in _ = await work.value }
        return work
    }

    /// Awaits any in-flight override writes. Used by tests to drain the queue
    /// before tearing down a temporary destination.
    func drainPendingPersists() async {
        await persistQueue?.value
    }

    /// Waits for every queued override and batch write (an Undo or Redo the
    /// user just made included), then clears the preview. Call this before
    /// planning a new preview: the planner reads `ReviewOverrides` on its own
    /// connection, so a write still in the queue would be missed.
    public func resetAfterPendingWrites() async {
        await drainPendingPersists()
        reset()
    }

    // MARK: - Camera-clock batch

    public func refreshLastBatch() async {
        guard let root = destinationRoot else {
            lastBatch = nil
            return
        }
        let result = await enqueueBatchWork(destinationRoot: root, requiresExistingDatabase: true) { _ in () }.value
        guard destinationRoot == root else { return }
        switch result {
        case .success(let output):
            if let ledger = output.ledger {
                lastBatch = ledger.first
            }
        case .failure(let error):
            if error is BatchDatabaseError {
                lastBatch = nil
            }
        }
    }

    public func applyBatch(
        _ preview: BatchClockPreview,
        correction: BatchClockCorrection
    ) async -> BatchClockApplyResult? {
        if isBatchWorkPending {
            await persistQueue?.value
        }
        guard let destinationRoot, !destinationRoot.isEmpty else {
            batchMessage = CoreL10n.text("Chronoframe needs a destination folder before it can fix the camera clock. Nothing was changed.")
            return nil
        }
        guard !rowsAreOutOfDate else {
            batchMessage = CoreL10n.text("The dates shown may be out of date, so nothing was changed. Rebuild the preview, then fix the camera clock.")
            return nil
        }
        guard correction.isValid else {
            batchMessage = CoreL10n.text("That is not a valid date change, so nothing was changed.")
            return nil
        }
        guard !preview.entries.isEmpty else {
            batchMessage = CoreL10n.text("No photos in this selection need a new date, so nothing was changed.")
            return nil
        }
        return await applyEntries(
            preview.entries,
            rows: preview.rows,
            kind: correction.kind,
            detail: Self.detailJSON(for: correction),
            destinationRoot: destinationRoot
        )
    }

    /// Undoes the batch the Undo button was showing when it was clicked, not
    /// whichever batch is newest when the queued write finally runs, so a second
    /// click (or Edit > Undo then the button) cannot undo an older batch too.
    public func undoLastBatch() async -> ReviewOverrideBatchUndoResult? {
        guard let destinationRoot, !destinationRoot.isEmpty, let targetID = lastBatch?.id else {
            batchMessage = CoreL10n.text("There is no camera clock correction to undo.")
            return nil
        }
        guard undoingBatchIDs.insert(targetID).inserted else { return nil }
        defer { undoingBatchIDs.remove(targetID) }
        batchNotice = nil
        beginPendingWrite()
        // The store follows in the completion, so a row edit waiting on the queue
        // never runs between the database undo and the rows.
        let pending = enqueueBatchWork(
            destinationRoot: destinationRoot,
            completion: { [weak self] result in
                guard let self else { return }
                if case .success = result {
                    // The Edit menu must not offer to undo or redo this batch again, and a
                    // row edit's step may hold a date it just undid. A preview loaded
                    // meanwhile has already dropped both.
                    if self.destinationRoot == destinationRoot {
                        self.clearUndoHistory()
                        self.batchMessage = nil
                    }
                }
                self.finishUndo(result, batchID: targetID, destinationRoot: destinationRoot)
            },
            work: { database in
                try database.undoReviewOverrideBatch(id: targetID, undoneAt: Date())
            }
        )
        await persistQueue?.value
        return try? await pending.value.get().value
    }

    /// Updates the loaded items for a batch that was written, keeps the pre-batch
    /// items for undo, marks the preview stale and registers one Undo step.
    func completeApply(
        _ result: BatchClockApplyResult,
        snapshots: [String: PreviewReviewItem],
        rows: [BatchClockPreviewRow]
    ) {
        let changed = rows.filter { $0.outcome == .changes && $0.newDate != nil }
        var updated = items
        let indexes = Self.indexes(of: updated)
        var written: [String: (date: Date, offset: Int?)] = [:]
        for row in changed {
            guard let newDate = row.newDate, let index = indexes[row.sourcePath] else { continue }
            updated[index].resolvedDate = newDate
            updated[index].dateSource = .userOverride
            updated[index].dateConfidence = .high
            updated[index].issues.removeAll {
                $0 == .unknownDate || $0 == .lowConfidenceDate || $0 == .conflictingDates
            }
            updated[index].alternativeDate = nil
            updated[index].dateConflictAccepted = nil
            updated[index].bucketTimeZoneOffsetSeconds = row.writtenBucketTimeZoneOffsetSeconds
            written[row.sourcePath] = (newDate, row.writtenBucketTimeZoneOffsetSeconds)
        }
        items = updated
        confirmedStale = true
        isStale = true
        batchMessage = nil
        batchNotice = .applied(count: result.applied)

        localBatchStates[result.batch.id] = LocalBatchState(
            createdAt: result.batch.createdAt,
            artifactPath: artifactPath,
            snapshots: snapshots,
            written: written
        )
        while localBatchStates.count > Self.retainedBatchCount,
              let oldest = localBatchStates.min(by: { $0.value.createdAt < $1.value.createdAt })?.key {
            localBatchStates[oldest] = nil
        }

        if let destinationRoot {
            registerBatchUndo(batch: result.batch, changedRows: changed, destinationRoot: destinationRoot)
        }
    }

    /// Enqueues the database undo of a batch; the loaded items and the stale flag
    /// follow when it succeeds. Used by the Undo step; `undoLastBatch` is the
    /// awaited route for the same write.
    func performUndo(of batch: ReviewOverrideBatchRecord, destinationRoot batchDestinationRoot: String? = nil) {
        guard let destinationRoot = batchDestinationRoot ?? destinationRoot else { return }
        batchMessage = nil
        batchNotice = nil
        beginPendingWrite()
        let batchID = batch.id
        enqueueBatchWork(
            destinationRoot: destinationRoot,
            completion: { [weak self] result in
                self?.finishUndo(result, batchID: batchID, destinationRoot: destinationRoot)
            },
            work: { database in
                try database.undoReviewOverrideBatch(id: batchID, undoneAt: Date())
            }
        )
    }

    /// The loaded items go back only once the database undo has succeeded, so a
    /// refused undo leaves the screen showing what the database still holds.
    private func finishUndo(
        _ result: Result<BatchDatabaseOutput<ReviewOverrideBatchUndoResult>, Error>,
        batchID: UUID,
        destinationRoot: String
    ) {
        switch result {
        case .failure(let error):
            endPendingWrite(succeeded: false)
            if self.destinationRoot == destinationRoot {
                batchMessage = Self.undoFailureMessage(for: error)
            }
        case .success(let output):
            guard self.destinationRoot == destinationRoot else {
                endPendingWrite(succeeded: false)
                return
            }
            followUndo(output.value, batchID: batchID)
            batchNotice = .undone(output.value)
            endPendingWrite(succeeded: true)
            if let ledger = output.ledger {
                lastBatch = ledger.first
            }
        }
    }

    private func applyEntries(
        _ entries: [ReviewOverrideBatchEntry],
        rows: [BatchClockPreviewRow],
        kind: String,
        detail: String,
        destinationRoot: String
    ) async -> BatchClockApplyResult? {
        await startApply(entries, rows: rows, kind: kind, detail: detail, destinationRoot: destinationRoot)()
    }

    /// Enqueues the write synchronously, so a drain that starts right after (a
    /// rebuilt preview) waits for it; the returned closure awaits the write and
    /// updates the store.
    private func startApply(
        _ entries: [ReviewOverrideBatchEntry],
        rows: [BatchClockPreviewRow],
        kind: String,
        detail: String,
        destinationRoot: String
    ) -> @MainActor () async -> BatchClockApplyResult? {
        let batchID = UUID()
        let createdAt = Date()
        let artifactAtStart = artifactPath

        beginPendingWrite()
        let landed = LandedApply()
        enqueueBatchWork(
            destinationRoot: destinationRoot,
            completion: { [weak self] outcome in
                landed.result = self?.finishApply(
                    outcome,
                    entries: entries,
                    rows: rows,
                    destinationRoot: destinationRoot,
                    artifactAtStart: artifactAtStart
                )
            },
            work: { database in
                let record = try database.applyReviewOverrideBatch(
                    id: batchID,
                    kind: kind,
                    detail: detail,
                    createdAt: createdAt,
                    entries: entries
                )
                try? database.pruneReviewOverrideBatches(keepNewest: PreviewReviewStore.retainedBatchCount)
                return record
            }
        )
        let queued = persistQueue

        return {
            await queued?.value
            return landed.result
        }
    }

    /// Carries what an apply's completion did back to the caller awaiting it.
    @MainActor
    private final class LandedApply {
        var result: BatchClockApplyResult?
    }

    private func finishApply(
        _ outcome: Result<BatchDatabaseOutput<ReviewOverrideBatchRecord>, Error>,
        entries: [ReviewOverrideBatchEntry],
        rows: [BatchClockPreviewRow],
        destinationRoot: String,
        artifactAtStart: String?
    ) -> BatchClockApplyResult? {
        switch outcome {
        case .failure(let error):
            endPendingWrite(succeeded: false)
            if let batchError = error as? ReviewOverrideBatchError, batchError == .tooManyEntries {
                batchMessage = CoreL10n.text("That is more photos than one correction can change at once, so nothing was changed. Try a smaller selection.")
            } else {
                batchMessage = CoreL10n.text("Chronoframe could not save the correction, so nothing was changed. Your original photos were not touched.")
            }
            return nil
        case .success(let output):
            let result = BatchClockApplyResult(batch: output.value, applied: entries.count)
            // The batch is written either way. Only the preview it was made from
            // takes its dates and its Undo step: another preview loaded meanwhile
            // may hold rows with the same paths, and out-of-date rows stay locked.
            guard self.destinationRoot == destinationRoot, artifactPath == artifactAtStart, !rowsAreOutOfDate else {
                endPendingWrite(succeeded: false)
                // This destination's preview was replaced during the write, so
                // its rows may not hold what was just written.
                if self.destinationRoot == destinationRoot {
                    markRowsOutOfDate()
                    batchNotice = .applied(count: result.applied)
                    lastBatch = output.ledger?.first ?? output.value
                }
                return result
            }
            endPendingWrite(succeeded: true)
            // Taken now, not when the write was queued: an undo still being written
            // then has put the rows back since, and they are what this batch replaces.
            completeApply(result, snapshots: snapshots(of: entries), rows: rows)
            lastBatch = output.ledger?.first ?? output.value
            return result
        }
    }

    /// The loaded items a batch is about to change, for its undo.
    private func snapshots(of entries: [ReviewOverrideBatchEntry]) -> [String: PreviewReviewItem] {
        let indexes = Self.indexes(of: items)
        var snapshots: [String: PreviewReviewItem] = [:]
        for entry in entries {
            if let index = indexes[entry.sourcePath] {
                snapshots[entry.sourcePath] = items[index]
            }
        }
        return snapshots
    }

    /// Brings the loaded rows in line with a database undo, or marks them out
    /// of date when fewer rows could be put back than were undone.
    private func followUndo(_ undone: ReviewOverrideBatchUndoResult, batchID: UUID) {
        if restoreLocalItems(forBatch: batchID) < undone.restored + undone.removed {
            markRowsOutOfDate()
        }
    }

    /// Puts the loaded items of a batch back from their snapshots, for the rows
    /// that still hold what the batch wrote, and returns how many it put back.
    /// The event name stays as it is now.
    private func restoreLocalItems(forBatch id: UUID) -> Int {
        guard let state = localBatchStates.removeValue(forKey: id),
              state.artifactPath == artifactPath else {
            return 0
        }
        var restoredCount = 0
        var updated = items
        let indexes = Self.indexes(of: updated)
        for (sourcePath, snapshot) in state.snapshots {
            guard let index = indexes[sourcePath],
                  let written = state.written[sourcePath] else {
                continue
            }
            let current = updated[index]
            guard current.dateSource == .userOverride,
                  let currentDate = current.resolvedDate,
                  abs(currentDate.timeIntervalSince(written.date)) < 0.5,
                  current.bucketTimeZoneOffsetSeconds == written.offset else {
                continue
            }
            var restored = snapshot
            restored.acceptedEventName = current.acceptedEventName
            updated[index] = restored
            restoredCount += 1
        }
        items = updated
        return restoredCount
    }

    private func undoTarget(for batchID: UUID) -> BatchUndoTarget {
        if let target = batchUndoTargets[batchID] { return target }
        let target = BatchUndoTarget()
        batchUndoTargets[batchID] = target
        return target
    }

    private func registerBatchUndo(
        batch: ReviewOverrideBatchRecord,
        changedRows: [BatchClockPreviewRow],
        destinationRoot: String
    ) {
        guard let undoManager else { return }
        let expectedSessionID = undoSessionID
        undoManager.registerUndo(withTarget: undoTarget(for: batch.id)) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      self.undoSessionID == expectedSessionID,
                      self.destinationRoot == destinationRoot else { return }
                self.performUndo(of: batch, destinationRoot: destinationRoot)
                self.registerBatchRedo(batch: batch, changedRows: changedRows, destinationRoot: destinationRoot)
            }
        }
        undoManager.setActionName(CoreL10n.text("Fix Camera Clock"))
    }

    private func registerBatchRedo(
        batch: ReviewOverrideBatchRecord,
        changedRows: [BatchClockPreviewRow],
        destinationRoot: String
    ) {
        guard let undoManager else { return }
        let expectedSessionID = undoSessionID
        undoManager.registerUndo(withTarget: undoTarget(for: batch.id)) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      self.undoSessionID == expectedSessionID,
                      self.destinationRoot == destinationRoot else { return }
                self.batchUndoTargets[batch.id] = nil
                self.redoBatch(batch: batch, changedRows: changedRows, destinationRoot: destinationRoot)
            }
        }
        undoManager.setActionName(CoreL10n.text("Fix Camera Clock"))
    }

    /// Redo writes the same entries again as a new batch, to the destination the
    /// batch belonged to. The write is enqueued before this returns.
    private func redoBatch(
        batch: ReviewOverrideBatchRecord,
        changedRows: [BatchClockPreviewRow],
        destinationRoot: String
    ) {
        guard !rowsAreOutOfDate else {
            batchMessage = CoreL10n.text("The dates shown may be out of date, so nothing was changed. Rebuild the preview, then fix the camera clock.")
            return
        }
        let entries = changedRows.compactMap { row -> ReviewOverrideBatchEntry? in
            guard let identity = row.identity, let newDate = row.newDate else { return nil }
            return ReviewOverrideBatchEntry(
                identity: identity,
                sourcePath: row.sourcePath,
                captureDate: newDate,
                bucketTimeZoneOffsetSeconds: row.writtenBucketTimeZoneOffsetSeconds
            )
        }
        guard !entries.isEmpty else { return }
        let finish = startApply(
            entries,
            rows: changedRows,
            kind: batch.kind,
            detail: batch.detail,
            destinationRoot: destinationRoot
        )
        Task { _ = await finish() }
    }

    private static func indexes(of items: [PreviewReviewItem]) -> [String: Int] {
        var indexes: [String: Int] = [:]
        for (index, item) in items.enumerated() where indexes[item.sourcePath] == nil {
            indexes[item.sourcePath] = index
        }
        return indexes
    }

    private static func detailJSON(for correction: BatchClockCorrection) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(correction),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    private static func undoFailureMessage(for error: Error) -> String {
        if let batchError = error as? ReviewOverrideBatchError, batchError == .notUndoable {
            return CoreL10n.text("There is no camera clock correction to undo.")
        }
        return CoreL10n.text("Chronoframe could not undo that correction. Your original photos were not touched.")
    }

    // MARK: - Batch database work

    private enum BatchDatabaseError: Error {
        case databaseMissing
    }

    private struct BatchDatabaseOutput<Value: Sendable>: Sendable {
        let value: Value
        /// The batches not yet undone after the work, newest first; nil when
        /// the ledger could not be read.
        let ledger: [ReviewOverrideBatchRecord]?
    }

    /// Runs `work` on one database connection, after every earlier write on the
    /// shared `persistQueue` has finished, so connections never overlap.
    /// `completion` runs on the main actor before the next queued write starts.
    @discardableResult
    private func enqueueBatchWork<Value: Sendable>(
        destinationRoot: String,
        requiresExistingDatabase: Bool = false,
        completion: (@MainActor (Result<BatchDatabaseOutput<Value>, Error>) -> Void)? = nil,
        work: @escaping @Sendable (OrganizerDatabase) throws -> Value
    ) -> Task<Result<BatchDatabaseOutput<Value>, Error>, Never> {
        let previous = persistQueue
        pendingBatchWorkCount += 1
        let task = Task { @MainActor () -> Result<BatchDatabaseOutput<Value>, Error> in
            await previous?.value
            let scope = self.makeDestinationScope(destinationRoot)
            defer { scope?.close() }
            do {
                let output = try await Self.runBatchWork(
                    destinationRoot: destinationRoot,
                    requiresExistingDatabase: requiresExistingDatabase,
                    work: work
                )
                return .success(output)
            } catch {
                return .failure(error)
            }
        }
        persistQueue = Task { @MainActor in
            let result = await task.value
            completion?(result)
            self.pendingBatchWorkCount -= 1
        }
        return task
    }

    private nonisolated static func runBatchWork<Value: Sendable>(
        destinationRoot: String,
        requiresExistingDatabase: Bool,
        work: @escaping @Sendable (OrganizerDatabase) throws -> Value
    ) async throws -> BatchDatabaseOutput<Value> {
        try await Task.detached(priority: .utility) {
            let databaseURL = URL(fileURLWithPath: destinationRoot, isDirectory: true)
                .appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename)
            // Reading the ledger must not create a database in a folder that has none.
            if requiresExistingDatabase,
               !FileManager.default.fileExists(atPath: databaseURL.path) {
                throw BatchDatabaseError.databaseMissing
            }
            let database = try OrganizerDatabase(url: databaseURL)
            defer { database.close() }
            let value = try work(database)
            return BatchDatabaseOutput(value: value, ledger: try? database.loadReviewOverrideBatches())
        }.value
    }

    public func acceptVisibleSuggestions() async {
        let visible = filteredItems.filter { $0.eventSuggestion?.suggestedName != nil }
        for item in visible {
            await acceptSuggestion(for: item)
        }
    }

    private func updateLocalItem(
        _ sourcePath: String,
        _ body: (inout PreviewReviewItem) -> Void
    ) {
        guard let index = items.firstIndex(where: { $0.sourcePath == sourcePath }) else {
            return
        }
        body(&items[index])
    }

    private nonisolated static func artifactStamp(at path: String) async -> ArtifactStamp {
        await Task.detached(priority: .userInitiated) {
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            return ArtifactStamp(
                modified: attributes?[.modificationDate] as? Date,
                size: (attributes?[.size] as? NSNumber)?.intValue
            )
        }.value
    }

    private nonisolated static func decodeItems(at path: String) async throws -> [PreviewReviewItem] {
        try await Task.detached(priority: .userInitiated) {
            let url = URL(fileURLWithPath: path)
            let data = try Data(contentsOf: url)
            // The file is written in one atomic replace, so bytes that are not
            // UTF-8 mean a damaged file. Report it like a malformed line rather
            // than show an empty review that reads as "nothing needs attention".
            guard let raw = String(data: data, encoding: .utf8) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: path])
            }

            let decoder = JSONDecoder()
            var items: [PreviewReviewItem] = []
            for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
                let lineData = Data(line.utf8)
                items.append(try decoder.decode(PreviewReviewItem.self, from: lineData))
            }
            return items
        }.value
    }

    private func persistOverride(
        _ override: ReviewOverride,
        destinationRoot: String
    ) async throws {
        let scope = makeDestinationScope(destinationRoot)
        defer { scope?.close() }
        // The actual database write lives in a `nonisolated static` (mirroring
        // `decodeItems`). Awaiting a nested `Task.detached().value` directly from
        // this `@MainActor` frame trips the Swift task allocator's LIFO check;
        // hopping off the actor first avoids it.
        try await Self.writeReviewOverride(override, destinationRoot: destinationRoot)
    }

    private nonisolated static func writeReviewOverride(
        _ override: ReviewOverride,
        destinationRoot: String
    ) async throws {
        try await Task.detached(priority: .utility) {
            let databaseURL = URL(fileURLWithPath: destinationRoot, isDirectory: true)
                .appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename)
            let database = try OrganizerDatabase(url: databaseURL)
            defer { database.close() }
            try database.saveReviewOverride(override)
        }.value
    }
}
