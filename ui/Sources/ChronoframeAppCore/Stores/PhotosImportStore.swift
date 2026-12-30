#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Combine
import Foundation

/// Live progress of a prepare or resume: counts include assets carried over
/// from a checkpoint, so `completed` of `total` is the whole import's state.
public struct PhotosPreparationProgress: Equatable, Sendable {
    public let total: Int
    public let completed: Int
    public let failed: Int
    public let currentAssetLabel: String?
    public let isWaitingForCloud: Bool
}

/// An interrupted import that can be resumed from its checkpoint.
public struct PhotosResumableImport: Equatable, Sendable {
    public let stagingDirectoryURL: URL
    public let checkpoint: PhotosImportCheckpoint
    public let readyCount: Int
    public let totalCount: Int
    public let interruptedAt: Date
    public let destinationMatches: Bool
}

/// What a prepared import holds beyond its originals, for the import summary.
/// Counts come from the checkpoint, so a resumed import reports every asset.
public struct PhotosImportEditedVersionCounts: Equatable, Sendable {
    /// Whether the import ran with "Include edited versions" on.
    public let includedEditedVersions: Bool
    /// Completed assets.
    public let originals: Int
    /// Completed assets that also have an edited file.
    public let editedVersions: Int
    /// Assets whose edited render could not be saved.
    public let couldNotSave: Int
    /// Assets whose edit (video or Live Photo) is not exported.
    public let notIncluded: Int
}

/// Thread-safe flag the export's `isCancelled` closure reads.
private final class PhotosPreparationCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
    func reset() { lock.withLock { cancelled = false } }
}

/// View-model for the Photos import workspace: authorization state, album and
/// asset browsing, multi-selection, and the read-only export that populates a
/// staging directory before handing off to the verified-transfer pipeline.
///
/// The store never touches Setup or a profile. `prepareImport` captures the
/// destination that is active at click time (via the injected capture) and
/// returns a fully-pinned `PhotosImportContext`; the caller then drives the
/// normal preview → consent → transfer flow. The Photos library is only ever
/// read.
@MainActor
public final class PhotosImportStore: ObservableObject {
    /// The organize destination captured at import time.
    public struct DestinationCapture: Equatable, Sendable {
        public let path: String
        public let bookmarkKeys: [String]
        public init(path: String, bookmarkKeys: [String]) {
            self.path = path
            self.bookmarkKeys = bookmarkKeys
        }
    }

    @Published public private(set) var authorization: PhotosAuthorizationStatus
    @Published public private(set) var albums: [PhotosAlbumSummary] = []
    @Published public private(set) var selectedAlbumID: String?
    @Published public private(set) var assets: [PhotosAssetSummary] = []
    @Published public private(set) var totalAssetCount: Int = 0
    @Published public private(set) var hasMorePages: Bool = false
    @Published public private(set) var selectedAssetIDs: Set<String> = []
    @Published public private(set) var isLoadingAssets: Bool = false
    @Published public private(set) var preparation: PhotosPreparationProgress?
    @Published public private(set) var resumable: PhotosResumableImport?
    /// A plain, reassuring status/error line for the UI. Never raw error text.
    @Published public private(set) var statusMessage: String?
    /// "Include edited versions" for the next import. Held only here, never
    /// persisted; it returns to off when the import it belongs to ends.
    @Published public var includeEditedVersions: Bool = false
    /// Counts of the most recently prepared import, for the import summary.
    @Published public private(set) var editedVersionCounts: PhotosImportEditedVersionCounts?

    private let access: any PhotosLibraryAccessing
    private let catalog: any PhotosCatalogReading
    private let exporter: any PhotosResourceExporting
    private let stagingParentURL: URL
    private let pageSize: Int
    private let checkpointStore: any PhotosImportCheckpointStoring
    private let stagingReferenceChecker: any PhotosStagingReferenceChecking
    private let exportExecutorFactory: (any PhotosResourceExporting) -> PhotosExportExecutor
    private let now: @Sendable () -> Date
    /// Progress checkpoints are written at most this often (seconds). Stop,
    /// pause, completion, failure and app termination always write at once.
    /// Losing the last interval's records to a crash is safe: those assets'
    /// files are unrecorded, so a resume deletes them
    /// (`removeUnrecordedFiles`) and exports the assets again under names the
    /// recorded checkpoint still reserves.
    private let progressSaveInterval: TimeInterval
    private let uptime: @Sendable () -> TimeInterval
    private var lastProgressSave: TimeInterval?
    private var hasUnsavedProgress = false
    private var trailingSave: Task<Void, Never>?
    private let cancellation = PhotosPreparationCancellation()
    /// The checkpoint of the export in flight; only `runExport` and the event
    /// handler it drives touch these.
    private var activeCheckpoint: PhotosImportCheckpoint?
    private var activeStagingDirectory: URL?
    /// Set when a progress checkpoint could not be written (most likely a full
    /// disk). The export is then stopped rather than carried on with progress
    /// the disk does not reflect.
    private var checkpointSaveFailed = false
    /// An asset's edited-render outcome, held from its `editedVersion…` event
    /// until its `.assetCompleted` records it with the asset in one checkpoint
    /// write, so a rolled-back asset leaves nothing behind.
    private var pendingEditedFile: PhotosExportedFile?
    private var pendingEditedFailure = false
    private var pendingEditedNotIncluded = false
    /// Staging directories handed out in a context whose run has not yet
    /// called `cleanupStaging(for:)`. A refresh must never treat these as
    /// consumed.
    private var preparedStagingPaths: Set<String> = []
    private var loadedPageCount = 0
    /// Each selected asset's summary, captured when it was selected, in
    /// selection order. Selections persist across albums and pages, so the
    /// export resolves from here rather than from the currently loaded
    /// `assets`, keeping the exported set equal to `selectedCount`.
    private var selectedSummaries: [PhotosAssetSummary] = []

    public init(
        access: any PhotosLibraryAccessing,
        catalog: any PhotosCatalogReading,
        exporter: any PhotosResourceExporting,
        stagingParentURL: URL,
        pageSize: Int = 120,
        checkpointStore: any PhotosImportCheckpointStoring = PhotosImportFileCheckpointStore(),
        stagingReferenceChecker: any PhotosStagingReferenceChecking = PendingCopyJobStagingReferenceChecker(),
        exportExecutorFactory: @escaping (any PhotosResourceExporting) -> PhotosExportExecutor = { PhotosExportExecutor(exporter: $0) },
        now: @escaping @Sendable () -> Date = Date.init,
        progressSaveInterval: TimeInterval = 1,
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.access = access
        self.catalog = catalog
        self.exporter = exporter
        self.stagingParentURL = stagingParentURL
        self.pageSize = max(1, pageSize)
        self.checkpointStore = checkpointStore
        self.stagingReferenceChecker = stagingReferenceChecker
        self.exportExecutorFactory = exportExecutorFactory
        self.now = now
        self.progressSaveInterval = max(0, progressSaveInterval)
        self.uptime = uptime
        self.authorization = access.currentAuthorization()
    }

    public var isPreparingImport: Bool { preparation != nil }

    public var selectedCount: Int { selectedAssetIDs.count }

    /// True when there is at least one selection, access is granted, and no
    /// export is already running.
    public var canImport: Bool {
        !selectedAssetIDs.isEmpty && !isPreparingImport && authorization.allowsReading
    }

    // MARK: - Authorization

    public func refreshAuthorization() {
        authorization = access.currentAuthorization()
        loadAlbumsIfAuthorized()
    }

    public func requestAccess() async {
        authorization = await access.requestReadAccess()
        loadAlbumsIfAuthorized()
    }

    /// Loads albums when access is granted and they have not been loaded yet.
    public func loadAlbumsIfAuthorized() {
        guard authorization.allowsReading, albums.isEmpty else { return }
        loadAlbums()
    }

    private func loadAlbums() {
        let list = catalog.albums()
        albums = list
        if selectedAlbumID == nil, let first = list.first {
            selectAlbum(id: first.id)
        }
    }

    // MARK: - Browsing

    public func selectAlbum(id: String) {
        guard let album = albums.first(where: { $0.id == id }) else { return }
        selectedAlbumID = id
        assets = []
        loadedPageCount = 0
        totalAssetCount = 0
        hasMorePages = false
        loadNextPage(for: album)
    }

    public func loadMoreAssets() {
        guard hasMorePages, !isLoadingAssets else { return }
        guard let id = selectedAlbumID, let album = albums.first(where: { $0.id == id }) else { return }
        loadNextPage(for: album)
    }

    private func loadNextPage(for album: PhotosAlbumSummary) {
        isLoadingAssets = true
        defer { isLoadingAssets = false }
        let page = catalog.assetPage(in: album, pageIndex: loadedPageCount, pageSize: pageSize)
        assets.append(contentsOf: page.assets)
        totalAssetCount = page.totalCount
        hasMorePages = page.hasMore
        loadedPageCount += 1
    }

    // MARK: - Selection

    public func toggleSelection(_ assetID: String) {
        if selectedAssetIDs.contains(assetID) {
            deselect(assetID)
            return
        }
        // Only importable media (photo/video) can be selected.
        guard let summary = assets.first(where: { $0.id == assetID }),
              summary.mediaKind.isImportable
        else { return }
        select(summary)
    }

    public func isSelected(_ assetID: String) -> Bool {
        selectedAssetIDs.contains(assetID)
    }

    public func clearSelection() {
        selectedAssetIDs.removeAll()
        selectedSummaries.removeAll()
    }

    /// Adds one asset to the selection, keeping `selectedAssetIDs` and
    /// `selectedSummaries` in sync. Every path that grows the selection goes
    /// through this single helper so the two collections can't drift apart
    /// the way they did before the BASH-02 fix.
    private func select(_ summary: PhotosAssetSummary) {
        selectedAssetIDs.insert(summary.id)
        selectedSummaries.append(summary)
    }

    /// Removes one asset from the selection, keeping both collections in sync.
    private func deselect(_ assetID: String) {
        selectedAssetIDs.remove(assetID)
        selectedSummaries.removeAll { $0.id == assetID }
    }

    // MARK: - Import preparation (read-only export into staging)

    /// Exports the current selection's originals into a fresh staging
    /// directory and returns a pinned import context, or nil (with a
    /// `statusMessage`) if there is nothing to import or the export failed.
    /// The Photos library is never modified. A new prepare supersedes any
    /// interrupted import (the UI confirms first).
    /// `includeEditedVersions` defaults to the store's toggle.
    public func prepareImport(destination: DestinationCapture?, includeEditedVersions: Bool? = nil) async -> PhotosImportContext? {
        guard !isPreparingImport else { return nil }
        guard let destination, !destination.path.isEmpty else {
            statusMessage = CoreL10n.text("Choose an organize destination before importing from Photos.")
            return nil
        }

        let plan = PhotosExportPlanner.plan(for: selectedSummaries)
        guard !plan.isEmpty else {
            statusMessage = CoreL10n.text("Select at least one photo or video to import.")
            return nil
        }

        statusMessage = nil

        // A new prepare supersedes whatever an earlier import left behind.
        // `preparedStagingPaths` is deliberately not cleared: a run may still
        // be reading an earlier prepared import until its `cleanupStaging`.
        // The superseded import's files are removed only once the new import
        // has saved its first checkpoint (see `runExport`), so a prepare that
        // fails early does not cost the earlier downloads.
        refreshResumableImport(destination: destination)
        let superseded = resumable?.stagingDirectoryURL

        let importID = UUID()
        let stagingDirectory = stagingParentURL.appendingPathComponent(importID.uuidString, isDirectory: true)
        let checkpoint = PhotosImportCheckpoint(
            importID: importID,
            createdAt: now(),
            destinationPath: destination.path,
            destinationBookmarkKeys: destination.bookmarkKeys,
            plan: plan,
            includeEditedVersions: includeEditedVersions ?? self.includeEditedVersions
        )
        return await runExport(
            checkpoint: checkpoint,
            stagingDirectory: stagingDirectory,
            destination: destination,
            supersedes: superseded
        )
    }

    /// Continues the interrupted import from its checkpoint, exporting only
    /// the assets that are not yet completed or failed.
    public func resumeImport(destination: DestinationCapture?) async -> PhotosImportContext? {
        guard let shown = resumable, !isPreparingImport else { return nil }
        // Resume the import the card showed, judged as it is now (destination
        // and staged files), never whichever import is newest at this moment.
        guard Self.isPlainDirectory(shown.stagingDirectoryURL),
              let resumable = resumableCandidate(at: shown.stagingDirectoryURL, destination: destination)
        else {
            refreshResumableImport(destination: destination)
            statusMessage = CoreL10n.text("That interrupted import is no longer available. Your Photos library was not changed.")
            return nil
        }
        self.resumable = resumable
        guard authorization.allowsReading else {
            statusMessage = CoreL10n.text("Chronoframe needs access to Photos to continue this import.")
            return nil
        }
        guard resumable.destinationMatches else {
            statusMessage = Self.destinationMismatchMessage
            return nil
        }

        statusMessage = nil
        guard removeUnrecordedFiles(in: resumable.stagingDirectoryURL, checkpoint: resumable.checkpoint) else {
            statusMessage = CoreL10n.text("Chronoframe couldn't prepare the Photos import. Your Photos library was not changed.")
            return nil
        }
        // Earlier failures are tried again: a cloud hiccup or a full disk is
        // usually gone by the time the user resumes.
        var checkpoint = resumable.checkpoint
        checkpoint.clearFailures()
        return await runExport(
            checkpoint: checkpoint,
            stagingDirectory: resumable.stagingDirectoryURL,
            destination: destination
        )
    }

    /// Asks the export in flight to stop after rolling back its current asset.
    /// Completed assets stay in staging with their checkpoint.
    public func cancelPreparation() {
        cancellation.cancel()
    }

    /// Deletes the interrupted import's staging directory.
    public func discardResumableImport() {
        guard !isPreparingImport, let resumable else { return }
        try? FileManager.default.removeItem(at: resumable.stagingDirectoryURL)
        self.resumable = nil
        includeEditedVersions = false
    }

    /// Finds the interrupted import to offer, if any. Looks at the staging
    /// parent's immediate subdirectories: the newest resumable checkpoint
    /// whose completed files are still present at their recorded size wins;
    /// every other subdirectory Chronoframe created (no checkpoint, consumed,
    /// damaged, or older) is removed. Anything else in the parent is left alone. Sizes are compared, not hashes: the planner re-hashes every
    /// prepared file at preview and aborts on any change.
    public func refreshResumableImport(destination: DestinationCapture?) {
        // The export in flight owns its directory; never judge it mid-run.
        guard !isPreparingImport else { return }

        let fileManager = FileManager.default
        guard let children = try? fileManager.contentsOfDirectory(
            at: stagingParentURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            resumable = nil
            return
        }

        var candidates: [PhotosResumableImport] = []
        for child in children {
            guard Self.isPlainDirectory(child) else { continue }
            if preparedStagingPaths.contains(child.standardizedFileURL.path) { continue }
            // Only ever delete what Chronoframe created: the staging parent can
            // be pointed at a folder that holds other things.
            guard Self.isChronoframeStagingDirectory(child) else { continue }

            guard let candidate = resumableCandidate(at: child, destination: destination) else {
                // A finished export is the source of its copy. If the person
                // quit mid-copy, the destination's pending jobs still read
                // from this folder and a resume fails without it.
                if isStillNeededByUnfinishedCopy(child) { continue }
                try? fileManager.removeItem(at: child)
                continue
            }
            candidates.append(candidate)
        }

        // Newest wins; createdAt then importID make a tie deterministic.
        candidates.sort {
            if $0.checkpoint.updatedAt != $1.checkpoint.updatedAt { return $0.checkpoint.updatedAt > $1.checkpoint.updatedAt }
            if $0.checkpoint.createdAt != $1.checkpoint.createdAt { return $0.checkpoint.createdAt > $1.checkpoint.createdAt }
            return $0.checkpoint.importID.uuidString > $1.checkpoint.importID.uuidString
        }
        for older in candidates.dropFirst() {
            try? fileManager.removeItem(at: older.stagingDirectoryURL)
        }
        resumable = candidates.first
        // The toggle and caption describe what Resume will do, so while an
        // import is offered they show its recorded choice (the view locks the
        // toggle then, so the two cannot drift apart).
        if let first = candidates.first {
            includeEditedVersions = first.checkpoint.includeEditedVersions
        }
    }

    /// How long a finished export is kept when its destination cannot be
    /// checked (offline volume, denied path, unreadable queue) and so cannot
    /// prove the folder unneeded. Past this it is removed: it can be many GB,
    /// and losing it costs only a repeat export, never a user file.
    private static let uncheckedStagingRetention: TimeInterval = 30 * 24 * 60 * 60

    /// True when the finished (`.ready`) export in `directory` must survive
    /// cleanup: a pending copy job still reads from it, or its destination
    /// cannot be checked and the export is recent. Reads only.
    private func isStillNeededByUnfinishedCopy(_ directory: URL) -> Bool {
        guard let checkpoint = checkpointStore.load(in: directory), checkpoint.state == .ready else { return false }
        switch stagingReferenceChecker.reference(
            toStagingDirectory: directory,
            destinationPath: checkpoint.destinationPath
        ) {
        case .referenced:
            return true
        case .unreferenced:
            return false
        case .undetermined:
            return now().timeIntervalSince(checkpoint.updatedAt) < Self.uncheckedStagingRetention
        }
    }

    /// The resumable import in `directory`, or nil when it has no usable
    /// checkpoint (missing, consumed, damaged or untrusted). Reads only.
    private func resumableCandidate(at directory: URL, destination: DestinationCapture?) -> PhotosResumableImport? {
        guard let loaded = checkpointStore.load(in: directory),
              loaded.isResumable,
              let checkpoint = Self.validatedCheckpoint(loaded, stagingDirectory: directory)
        else { return nil }
        return PhotosResumableImport(
            stagingDirectoryURL: directory,
            checkpoint: checkpoint,
            readyCount: checkpoint.completed.count,
            totalCount: checkpoint.plan.entries.count,
            interruptedAt: checkpoint.updatedAt,
            destinationMatches: Self.pathsMatch(checkpoint.destinationPath, destination?.path)
        )
    }

    /// Deletes a finished import's staging directory. Safe to call more than
    /// once; a missing directory is not an error.
    ///
    /// Returns what the destination's copy queue said about the folder.
    @discardableResult
    public func cleanupStaging(for context: PhotosImportContext) -> PhotosStagingReference {
        preparedStagingPaths.remove(context.stagingDirectoryURL.standardizedFileURL.path)
        // A copy that stopped, failed or hit the free limit leaves pending
        // jobs that still read from this folder; if the destination cannot be
        // checked right now (.undetermined, e.g. drive disconnected or scope
        // closed), retain the staging folder until launch cleanup confirms it
        // is unreferenced (CF-33).
        let reference = stagingReferenceChecker.reference(
            toStagingDirectory: context.stagingDirectoryURL,
            destinationPath: context.destinationPath
        )
        if reference == .unreferenced {
            try? FileManager.default.removeItem(at: context.stagingDirectoryURL)
        }
        includeEditedVersions = false
        return reference
    }

    /// Asks again after `cleanupStaging(for:)` could not tell. Right after a copy
    /// the queue can be locked for a moment by whoever reads it next; without a
    /// second look the used folder stayed until the next launch. A drive that is
    /// really gone still answers `.undetermined` every time, and the folder stays.
    public func retryCleanupStaging(
        for context: PhotosImportContext,
        delays: [Duration] = [.milliseconds(500), .seconds(2), .seconds(5)]
    ) async {
        let directory = context.stagingDirectoryURL
        for delay in delays {
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            // An import that uses this folder again owns it now.
            guard !preparedStagingPaths.contains(directory.standardizedFileURL.path),
                  activeStagingDirectory?.standardizedFileURL != directory.standardizedFileURL else { return }
            switch stagingReferenceChecker.reference(
                toStagingDirectory: directory,
                destinationPath: context.destinationPath
            ) {
            case .undetermined:
                continue
            case .referenced:
                return
            case .unreferenced:
                try? FileManager.default.removeItem(at: directory)
                return
            }
        }
    }

    // MARK: - Export driver

    private func runExport(
        checkpoint initial: PhotosImportCheckpoint,
        stagingDirectory: URL,
        destination: DestinationCapture?,
        supersedes: URL? = nil
    ) async -> PhotosImportContext? {
        cancellation.reset()
        checkpointSaveFailed = false
        editedVersionCounts = nil
        var checkpoint = initial
        checkpoint.setState(.inProgress, at: now())
        activeCheckpoint = checkpoint
        activeStagingDirectory = stagingDirectory
        preparation = PhotosPreparationProgress(
            total: checkpoint.plan.entries.count,
            completed: checkpoint.completed.count,
            failed: checkpoint.failures.count,
            currentAssetLabel: nil,
            isWaitingForCloud: false
        )
        guard saveProgress(checkpoint, in: stagingDirectory) else {
            if !initial.completed.isEmpty {
                // A resume that could not save: what the earlier run prepared and its
                // checkpoint are still on disk, so leave them and keep the resume offer.
                finishExport()
                refreshResumableImport(destination: destination)
                statusMessage = CorePlurals.importProgressNotSaved(completed: initial.completed.count, total: initial.plan.entries.count)
                return nil
            }
            // Nothing was exported yet, so there is nothing to keep or resume.
            finishExport()
            removeEmptyImportDirectory(stagingDirectory)
            refreshResumableImport(destination: destination)
            statusMessage = CoreL10n.text("Chronoframe couldn't prepare the Photos import. Your Photos library was not changed.")
            return nil
        }
        if let supersedes {
            try? FileManager.default.removeItem(at: supersedes)
            resumable = nil
        }

        // Events are delivered in order through one stream and applied on the
        // main actor; the stream is drained before the outcome is judged.
        let (events, continuation) = AsyncStream.makeStream(of: PhotosExportEvent.self)
        let consumer = Task { @MainActor [weak self] in
            for await event in events {
                self?.handle(event)
            }
        }
        let flag = cancellation

        do {
            _ = try await exportExecutorFactory(exporter).export(
                plan: PhotosExportPlan(entries: checkpoint.remainingEntries),
                to: stagingDirectory,
                reservedFilenames: checkpoint.reservedFilenames,
                includeEditedVersions: checkpoint.includeEditedVersions,
                isCancelled: { flag.isCancelled },
                onEvent: { continuation.yield($0) }
            )
            continuation.finish()
            await consumer.value
            if checkpointSaveFailed {
                return stopForCheckpointFailure(fallback: checkpoint, in: stagingDirectory, destination: destination)
            }

            var finished = activeCheckpoint ?? checkpoint
            finished.setState(.ready, at: now())
            // A pending copy needs a durable ready checkpoint so that relaunch
            // cleanup never mistakes its source for an interrupted export.
            guard saveProgress(finished, in: stagingDirectory) else {
                return stopForCheckpointFailure(fallback: checkpoint, in: stagingDirectory, destination: destination)
            }
            finishExport()
            resumable = nil
            editedVersionCounts = Self.editedVersionCounts(of: finished)

            guard !finished.completed.isEmpty else {
                removeEmptyImportDirectory(stagingDirectory)
                statusMessage = CoreL10n.text("Chronoframe couldn't read the selected items from Photos, so there is nothing to import. Your Photos library was not changed.")
                return nil
            }
            if !finished.failures.isEmpty {
                statusMessage = CorePlurals.photosItemsUnreadable(finished.failures.count)
            }
            preparedStagingPaths.insert(stagingDirectory.standardizedFileURL.path)
            // Staged path -> Photos asset identifier, for the run's outcome record.
            var assetIdentifiersByStagedPath: [String: String] = [:]
            for record in finished.completed {
                for file in record.files { assetIdentifiersByStagedPath[file.path] = record.assetID }
                if let edited = record.editedFile { assetIdentifiersByStagedPath[edited.path] = record.assetID }
            }
            return PhotosImportContext(
                importID: finished.importID,
                stagingDirectoryURL: stagingDirectory,
                destinationPath: finished.destinationPath,
                // The current capture's keys, not the ones saved at prepare time: a
                // resume only proves the path matches, and the manual key may have
                // been re-pointed since. The saved keys are the fallback.
                destinationBookmarkKeys: destination?.bookmarkKeys ?? finished.destinationBookmarkKeys,
                assetIDs: finished.exportedAssetIDs,
                sourceDateHints: finished.mergedSourceDateHints,
                assetIdentifiersByStagedPath: assetIdentifiersByStagedPath
            )
        } catch is CancellationError {
            continuation.finish()
            await consumer.value
            if checkpointSaveFailed {
                return stopForCheckpointFailure(fallback: checkpoint, in: stagingDirectory, destination: destination)
            }
            let kept = pauseExport(.stopped, fallback: checkpoint, in: stagingDirectory)
            refreshResumableImport(destination: destination)
            statusMessage = CorePlurals.importStopped(completed: kept.completed.count, total: kept.plan.entries.count)
            return nil
        } catch is PhotosExportStop {
            continuation.finish()
            await consumer.value
            if checkpointSaveFailed {
                return stopForCheckpointFailure(fallback: checkpoint, in: stagingDirectory, destination: destination)
            }
            let kept = pauseExport(.lowSpace, fallback: checkpoint, in: stagingDirectory)
            refreshResumableImport(destination: destination)
            statusMessage = CorePlurals.importPausedLowSpace(completed: kept.completed.count, total: kept.plan.entries.count)
            return nil
        } catch {
            continuation.finish()
            await consumer.value
            if checkpointSaveFailed {
                return stopForCheckpointFailure(fallback: checkpoint, in: stagingDirectory, destination: destination)
            }
            let current = activeCheckpoint ?? checkpoint
            if current.completed.isEmpty {
                finishExport()
                removeEmptyImportDirectory(stagingDirectory)
            } else {
                _ = pauseExport(.stopped, fallback: checkpoint, in: stagingDirectory)
            }
            refreshResumableImport(destination: destination)
            statusMessage = CoreL10n.text("Chronoframe couldn't prepare the Photos import. Your Photos library was not changed.")
            return nil
        }
    }

    /// Saves a progress checkpoint, remembering a failure so the export stops.
    private func saveProgress(_ checkpoint: PhotosImportCheckpoint, in stagingDirectory: URL) -> Bool {
        do {
            try checkpointStore.save(checkpoint, in: stagingDirectory)
            lastProgressSave = uptime()
            hasUnsavedProgress = false
            return true
        } catch {
            checkpointSaveFailed = true
            return false
        }
    }

    /// Ends an export whose progress could not be saved, as the low-space pause
    /// does. What the disk accepted is kept and offered for resume; a file the
    /// checkpoint never recorded is removed by the resume before it exports.
    private func stopForCheckpointFailure(
        fallback: PhotosImportCheckpoint,
        in stagingDirectory: URL,
        destination: DestinationCapture?
    ) -> PhotosImportContext? {
        // The write just failed. Report only the checkpoint that survived on disk,
        // including when the last few assets were coalesced into the ready save.
        finishExport()
        refreshResumableImport(destination: destination)
        let kept = checkpointStore.load(in: stagingDirectory)?.completed.count
        statusMessage = CorePlurals.importProgressNotSaved(completed: kept ?? 0, total: fallback.plan.entries.count)
        return nil
    }

    /// Marks the in-flight checkpoint `state`, saves it and ends the export.
    private func pauseExport(
        _ state: PhotosImportCheckpointState,
        fallback: PhotosImportCheckpoint,
        in stagingDirectory: URL
    ) -> PhotosImportCheckpoint {
        var paused = activeCheckpoint ?? fallback
        paused.setState(state, at: now())
        try? checkpointStore.save(paused, in: stagingDirectory)
        finishExport()
        return paused
    }

    private func finishExport() {
        trailingSave?.cancel()
        trailingSave = nil
        hasUnsavedProgress = false
        lastProgressSave = nil
        activeCheckpoint = nil
        activeStagingDirectory = nil
        preparation = nil
    }

    /// Writes the in-memory progress now if it is ahead of the disk. Called
    /// when the app terminates mid-export; a failure is ignored because the
    /// last saved checkpoint is still resumable.
    public func flushPendingProgress() {
        guard hasUnsavedProgress, let checkpoint = activeCheckpoint, let directory = activeStagingDirectory else { return }
        _ = saveProgress(checkpoint, in: directory)
    }

    /// Records `checkpoint` as the export's progress and writes it unless one
    /// was written within `progressSaveInterval`; a skipped write is picked up
    /// by a trailing save so a long asset never leaves finished ones unsaved.
    /// Returns false when a write failed (the export is stopped).
    private func recordProgress(_ checkpoint: PhotosImportCheckpoint, in stagingDirectory: URL) -> Bool {
        let due = lastProgressSave.map { uptime() - $0 >= progressSaveInterval } ?? true
        if due {
            guard saveProgress(checkpoint, in: stagingDirectory) else { return false }
            activeCheckpoint = checkpoint
            return true
        }
        activeCheckpoint = checkpoint
        hasUnsavedProgress = true
        if trailingSave == nil {
            let delay = progressSaveInterval
            trailingSave = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.trailingSave = nil
                guard self.hasUnsavedProgress, !self.checkpointSaveFailed,
                      let pending = self.activeCheckpoint, let directory = self.activeStagingDirectory
                else { return }
                if !self.saveProgress(pending, in: directory) { self.cancellation.cancel() }
            }
        }
        return true
    }

    /// Applies one executor event: progress, and the checkpoint write that
    /// follows every completed or failed asset.
    private func handle(_ event: PhotosExportEvent) {
        // After a failed save nothing more is recorded: the disk is the truth.
        guard !checkpointSaveFailed,
              var checkpoint = activeCheckpoint,
              let stagingDirectory = activeStagingDirectory,
              let progress = preparation
        else { return }

        func updated(
            completed: Int? = nil,
            failed: Int? = nil,
            label: String?,
            waiting: Bool
        ) -> PhotosPreparationProgress {
            PhotosPreparationProgress(
                total: progress.total,
                completed: completed ?? progress.completed,
                failed: failed ?? progress.failed,
                currentAssetLabel: label,
                isWaitingForCloud: waiting
            )
        }

        switch event {
        case .assetStarted(let assetID, _, _):
            pendingEditedFile = nil
            pendingEditedFailure = false
            pendingEditedNotIncluded = false
            let label = selectedSummaries.first { $0.id == assetID }?.originalFilename
            preparation = updated(label: label, waiting: false)
        case .resourceProgress(_, let fraction):
            if fraction < 1, !progress.isWaitingForCloud {
                preparation = updated(label: progress.currentAssetLabel, waiting: true)
            }
        case .editedVersionSaved(_, let file):
            pendingEditedFile = file
        case .editedVersionFailed:
            pendingEditedFailure = true
        case .editedVersionNotIncluded:
            pendingEditedNotIncluded = true
        case .assetCompleted(let assetID, let files, let hints):
            checkpoint.recordCompleted(
                PhotosCompletedAssetRecord(assetID: assetID, files: files, sourceDateHints: hints, editedFile: pendingEditedFile),
                at: now()
            )
            if pendingEditedFailure {
                checkpoint.recordVariantFailure(PhotosVariantFailure(assetID: assetID, reason: .editedRenderUnavailable), at: now())
            }
            if pendingEditedNotIncluded {
                checkpoint.recordEditedNotIncluded(assetID: assetID, at: now())
            }
            pendingEditedFile = nil
            pendingEditedFailure = false
            pendingEditedNotIncluded = false
            guard recordProgress(checkpoint, in: stagingDirectory) else {
                cancellation.cancel()
                return
            }
            preparation = updated(completed: progress.completed + 1, label: nil, waiting: false)
        case .assetFailed(let assetID, let message):
            checkpoint.recordFailure(PhotosAssetExportFailure(assetID: assetID, message: message), at: now())
            guard recordProgress(checkpoint, in: stagingDirectory) else {
                cancellation.cancel()
                return
            }
            preparation = updated(failed: progress.failed + 1, label: nil, waiting: false)
        }
    }

    /// Before a resume, deletes whatever a crash left in the staging directory
    /// that the checkpoint does not record (a half-written asset, a hidden
    /// temp file), so a partial unit can never reach the transfer pipeline.
    /// The export stages flat, so only immediate children are examined. The
    /// checkpoint file and every recorded file are never removed. Returns
    /// false, having exported nothing, if the directory cannot be listed or
    /// any such entry cannot be removed.
    private func removeUnrecordedFiles(in stagingDirectory: URL, checkpoint: PhotosImportCheckpoint) -> Bool {
        let fileManager = FileManager.default
        guard let children = try? fileManager.contentsOfDirectory(
            at: stagingDirectory, includingPropertiesForKeys: nil, options: []
        ) else { return false }
        let recorded = checkpoint.reservedFilenames
        var allRemoved = true
        for child in children {
            let name = child.lastPathComponent
            if name == PhotosImportCheckpoint.filename || recorded.contains(name) { continue }
            do {
                try fileManager.removeItem(at: child)
            } catch {
                allRemoved = false
            }
        }
        return allRemoved
    }

    /// Removes an import directory that holds nothing worth keeping, then its
    /// parent if that leaves the parent empty. A parent that still holds
    /// anything is never touched.
    private func removeEmptyImportDirectory(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
        if let remaining = try? FileManager.default.contentsOfDirectory(atPath: stagingParentURL.path), remaining.isEmpty {
            try? FileManager.default.removeItem(at: stagingParentURL)
        }
    }

    // MARK: - Helpers

    private static func editedVersionCounts(of checkpoint: PhotosImportCheckpoint) -> PhotosImportEditedVersionCounts {
        PhotosImportEditedVersionCounts(
            includedEditedVersions: checkpoint.includeEditedVersions,
            originals: checkpoint.completed.count,
            editedVersions: checkpoint.completed.filter { $0.editedFile != nil }.count,
            couldNotSave: Set(checkpoint.variantFailures.map(\.assetID)).count,
            notIncluded: Set(checkpoint.editedNotIncludedAssetIDs).count
        )
    }

    private static let destinationMismatchMessage =
        CoreL10n.text("This import was prepared for a different destination. Choose that destination again to resume, or discard it.")

    private static func pathsMatch(_ a: String, _ b: String?) -> Bool {
        guard let b else { return false }
        return URL(fileURLWithPath: a).standardizedFileURL.path == URL(fileURLWithPath: b).standardizedFileURL.path
    }

    private static func isPlainDirectory(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    /// A directory Chronoframe created: named by an import UUID (how
    /// `prepareImport` names it) or holding the checkpoint file.
    private static func isChronoframeStagingDirectory(_ directory: URL) -> Bool {
        if UUID(uuidString: directory.lastPathComponent) != nil { return true }
        return FileManager.default.fileExists(
            atPath: directory.appendingPathComponent(PhotosImportCheckpoint.filename).path
        )
    }

    /// The checkpoint to resume from, or nil when it cannot be trusted. Every
    /// recorded file must lie inside the staging directory (symlinks resolved)
    /// and be a regular file at its recorded size. An asset with no recorded
    /// source-date hint cannot be checked, so only that asset is dropped from
    /// the checkpoint and exported again; the rest are kept.
    private static func validatedCheckpoint(
        _ checkpoint: PhotosImportCheckpoint,
        stagingDirectory: URL
    ) -> PhotosImportCheckpoint? {
        let root = stagingDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        var reexport: Set<String> = []
        for record in checkpoint.completed {
            var missingHint = false
            for file in record.files {
                let resolved = URL(fileURLWithPath: file.path).resolvingSymlinksInPath().standardizedFileURL.path
                guard resolved.hasPrefix(root + "/") else { return nil }
                guard let hint = record.sourceDateHints[SourceDateHint.pathKey(for: file.path)] else {
                    missingHint = true
                    continue
                }
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                      attributes[.type] as? FileAttributeType == .typeRegular,
                      let size = (attributes[.size] as? NSNumber)?.int64Value,
                      hint.identity.size == size
                else { return nil }
            }
            if missingHint { reexport.insert(record.assetID) }
        }
        guard !reexport.isEmpty else { return checkpoint }
        var pruned = checkpoint
        pruned.discardCompleted(assetIDs: reexport)
        return pruned
    }
}
