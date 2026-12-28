import Combine
import Foundation
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif

@MainActor
final class RunCoordinator {
    private let preferencesStore: PreferencesStore
    private let setupStore: SetupStore
    private let historyStore: HistoryStore
    private let runSessionStore: RunSessionStore
    private let finderService: any FinderServicing
    private let showSettingsWindowAction: @MainActor () -> Void
    private let navigate: @MainActor (AppRoute) -> Void
    private let canStartRun: @MainActor () -> Bool
    private let makeSecurityScope: @MainActor (RunConfiguration) -> SecurityScopedFolderAccess?
    private let makeWatchedImportSecurityScope: @MainActor (WatchedImportContext) -> SecurityScopedFolderAccess?
    private let makePhotosImportSecurityScope: @MainActor (PhotosImportContext) -> SecurityScopedFolderAccess?
    private let cleanupPhotosStaging: @MainActor (PhotosImportContext) -> Void
    private let reportTransientError: @MainActor (String) -> Void

    /// Set while a watched-source Review & Import flow is in flight
    /// (preview shown, transfer not yet finished). `startTransfer()`
    /// consumes it instead of building a configuration from Setup, so
    /// the import runs against the context's pinned source/destination
    /// regardless of profile or manual-path state.
    private(set) var activeWatchedImportContext: WatchedImportContext?
    /// Set while an Apple Photos Review & Import flow is in flight. Mirrors
    /// the watched context; the pinned source is the export staging directory.
    private(set) var activePhotosImportContext: PhotosImportContext?
    /// The edited-version counts of the Photos import the current or last run
    /// belongs to. Display only: kept after the run so its summary can show
    /// them, and cleared whenever a run from any other source starts.
    private(set) var photosImportEditedVersionCounts: PhotosImportEditedVersionCounts?
    /// Where the last finished transfer came from. The completion sink consumes
    /// the import contexts when a transfer ends, so this is what lets a follow-up
    /// ("preview what is left" after an unlock) go back to the same place instead
    /// of previewing whatever Setup happens to point at. Cleared whenever a new
    /// run starts.
    enum LastTransferOrigin: Equatable {
        case watched(WatchedImportContext)
        /// The staging directory is deleted when the run ends, so it cannot be
        /// previewed again; the person starts the next import from Photos.
        case photos
        case setup(sourcePath: String, destinationPath: String)
    }
    private(set) var lastTransferOrigin: LastTransferOrigin?
    private var completionCancellable: AnyCancellable?

    init(
        preferencesStore: PreferencesStore,
        setupStore: SetupStore,
        historyStore: HistoryStore,
        runSessionStore: RunSessionStore,
        finderService: any FinderServicing,
        showSettingsWindowAction: @escaping @MainActor () -> Void,
        navigate: @escaping @MainActor (AppRoute) -> Void,
        canStartRun: @escaping @MainActor () -> Bool,
        makeSecurityScope: @escaping @MainActor (RunConfiguration) -> SecurityScopedFolderAccess? = { _ in nil },
        makeWatchedImportSecurityScope: @escaping @MainActor (WatchedImportContext) -> SecurityScopedFolderAccess? = { _ in nil },
        makePhotosImportSecurityScope: @escaping @MainActor (PhotosImportContext) -> SecurityScopedFolderAccess? = { _ in nil },
        cleanupPhotosStaging: @escaping @MainActor (PhotosImportContext) -> Void = { _ in },
        reportTransientError: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.preferencesStore = preferencesStore
        self.setupStore = setupStore
        self.historyStore = historyStore
        self.runSessionStore = runSessionStore
        self.finderService = finderService
        self.showSettingsWindowAction = showSettingsWindowAction
        self.navigate = navigate
        self.canStartRun = canStartRun
        self.makeSecurityScope = makeSecurityScope
        self.makeWatchedImportSecurityScope = makeWatchedImportSecurityScope
        self.makePhotosImportSecurityScope = makePhotosImportSecurityScope
        self.cleanupPhotosStaging = cleanupPhotosStaging
        self.reportTransientError = reportTransientError

        // A finished (or failed/cancelled) transfer consumes the active import
        // context; a failed or cancelled preview invalidates it. A successful
        // preview (.dryRunFinished) keeps it alive for the upcoming transfer.
        // Photos imports additionally clean up their staging directory once
        // consumed, regardless of outcome.
        completionCancellable = runSessionStore.$lastRunCompletion.sink { [weak self] record in
            guard let record else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let consume = record.mode == .transfer
                    || record.status == .failed
                    || record.status == .cancelled
                guard consume else { return }
                if record.mode == .transfer {
                    if let watched = self.activeWatchedImportContext {
                        self.lastTransferOrigin = .watched(watched)
                    } else if self.activePhotosImportContext != nil {
                        self.lastTransferOrigin = .photos
                    } else if let source = record.configuration?.sourcePath ?? record.resolvedSourcePath,
                              let destination = record.configuration?.destinationPath ?? record.resolvedDestinationPath {
                        self.lastTransferOrigin = .setup(sourcePath: source, destinationPath: destination)
                    } else {
                        self.lastTransferOrigin = nil
                    }
                }
                if self.activeWatchedImportContext != nil {
                    self.activeWatchedImportContext = nil
                }
                if let photos = self.activePhotosImportContext {
                    self.cleanupPhotosStaging(photos)
                    self.activePhotosImportContext = nil
                }
            }
        }
    }

    func startPreview() async {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        guard canStartRun() else { return }
        // `canStartRun` is also true during an import; Setup's list is not.
        guard setupStore.blockingUnreachableSources.isEmpty else { return }
        lastTransferOrigin = nil
        // A Setup-driven preview replaces any pending import (watched or Photos).
        activeWatchedImportContext = nil
        discardPhotosImportContext()
        navigate(.organize(.run))
        let configuration = setupStore.makeConfiguration(preferences: preferencesStore, mode: .preview)
        await runSessionStore.requestRun(
            mode: .preview,
            configuration: configuration,
            securityScope: makeSecurityScope(configuration)
        )
    }

    /// Watched-source Review & Import entry point. Deliberately does NOT
    /// gate on `canStartRun()` (which validates Setup paths) — the
    /// context carries its own validated source and destination.
    func startPreview(importContext: WatchedImportContext) async {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        lastTransferOrigin = nil
        // Only one import may be pending at a time.
        discardPhotosImportContext()
        activeWatchedImportContext = importContext
        navigate(.organize(.run))
        let configuration = makeConfiguration(from: importContext, mode: .preview)
        await runSessionStore.requestRun(
            mode: .preview,
            configuration: configuration,
            securityScope: makeWatchedImportSecurityScope(importContext)
        )
    }

    /// Apple Photos Review & Import entry point. Like the watched entry point
    /// it does NOT gate on `canStartRun()` (Setup paths are irrelevant); the
    /// context carries its own validated staging source and destination.
    func startPreview(
        photosImportContext: PhotosImportContext,
        editedVersionCounts: PhotosImportEditedVersionCounts? = nil
    ) async {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        lastTransferOrigin = nil
        activeWatchedImportContext = nil
        if let prior = activePhotosImportContext,
           prior.stagingDirectoryURL.standardizedFileURL.path != photosImportContext.stagingDirectoryURL.standardizedFileURL.path {
            cleanupPhotosStaging(prior)
        }
        activePhotosImportContext = photosImportContext
        photosImportEditedVersionCounts = editedVersionCounts
        navigate(.organize(.run))
        let configuration = makeConfiguration(from: photosImportContext, mode: .preview)
        await runSessionStore.requestRun(
            mode: .preview,
            configuration: configuration,
            securityScope: makePhotosImportSecurityScope(photosImportContext)
        )
    }

    /// Previews what is left at the place the last finished transfer came from.
    /// A watched-source import goes back to its pinned source; an Apple Photos
    /// import cannot (its staging was cleaned up), so the person is taken to
    /// Photos to start the next one; a Setup run is previewed only while Setup
    /// still points at the same folders. Anything else does nothing rather than
    /// previewing a folder the person did not just copy from.
    func startPreviewOfLastTransferSource() async {
        switch lastTransferOrigin {
        case let .watched(context):
            await startPreview(importContext: context)
        case .photos:
            navigate(.photos)
        case let .setup(sourcePath, destinationPath):
            let current = setupStore.makeConfiguration(preferences: preferencesStore, mode: .preview)
            let profile = setupStore.activeProfile
            let currentSource = profile?.sourcePath ?? current.sourcePath
            let currentDestination = profile?.destinationPath ?? current.destinationPath
            guard Self.pathsMatch(currentSource, sourcePath),
                  Self.pathsMatch(currentDestination, destinationPath) else { return }
            await startPreview()
        case nil:
            return
        }
    }

    /// - Parameter batch: when present, copy only these confirmed files (T15).
    ///   Everything else about the run is identical, including which import
    ///   context it belongs to — a batch offered during a watched-source or
    ///   Photos import has to run against that same source, not the Setup one.
    func startTransfer(batch: FreeTestBatchSelection? = nil) async {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        lastTransferOrigin = nil
        if let context = activeWatchedImportContext {
            await startWatchedTransfer(context: context, batch: batch)
            return
        }
        if let context = activePhotosImportContext {
            await startPhotosTransfer(context: context, batch: batch)
            return
        }
        guard canStartRun(), setupStore.blockingUnreachableSources.isEmpty else { return }
        photosImportEditedVersionCounts = nil
        navigate(.organize(.run))
        let configuration = setupStore.makeConfiguration(preferences: preferencesStore, mode: .transfer)
        await runSessionStore.requestRun(
            mode: .transfer,
            configuration: configuration,
            securityScope: makeSecurityScope(configuration),
            batch: batch
        )
    }

    private func startWatchedTransfer(context: WatchedImportContext, batch: FreeTestBatchSelection? = nil) async {
        // Revalidate before mutation: the destination the user is looking
        // at must still be the one the preview targeted. A change cancels
        // with a clear message — it never silently retargets in either
        // direction. (Engine preflight independently re-checks overlap.)
        let activeDestination = setupStore.destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.pathsMatch(activeDestination, context.destinationPath) else {
            activeWatchedImportContext = nil
            reportTransientError(
                String(localized: "The destination changed after this import was previewed. Open Sources and use Review & Import again.", bundle: .module)
            )
            return
        }
        navigate(.organize(.run))
        let configuration = makeConfiguration(from: context, mode: .transfer)
        await runSessionStore.requestRun(
            mode: .transfer,
            configuration: configuration,
            securityScope: makeWatchedImportSecurityScope(context),
            batch: batch
        )
    }

    /// Apple Photos transfer. Revalidates the pinned destination before
    /// mutation exactly like the watched path; a change cancels with a clear
    /// message rather than retargeting. The staging source is app-owned.
    private func startPhotosTransfer(context: PhotosImportContext, batch: FreeTestBatchSelection? = nil) async {
        let activeDestination = setupStore.destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.pathsMatch(activeDestination, context.destinationPath) else {
            discardPhotosImportContext()
            reportTransientError(
                String(localized: "The destination changed after this import was previewed. Open Photos and use Review & Import again.", bundle: .module)
            )
            return
        }
        navigate(.organize(.run))
        let configuration = makeConfiguration(from: context, mode: .transfer)
        await runSessionStore.requestRun(
            mode: .transfer,
            configuration: configuration,
            securityScope: makePhotosImportSecurityScope(context),
            batch: batch
        )
    }

    /// Watched-import runs mirror `SetupStore.makeConfiguration` for all
    /// preference-driven settings, but pin the paths from the context and
    /// never carry a profile name (profile resolution could rewrite them).
    private func makeConfiguration(from context: WatchedImportContext, mode: RunMode) -> RunConfiguration {
        RunConfiguration(
            mode: mode,
            sourcePath: context.sourceURL.path,
            destinationPath: context.destinationPath,
            profileName: nil,
            verifyCopies: preferencesStore.verifyCopies,
            parallelTransferEnabled: preferencesStore.parallelTransferEnabled,
            workerCount: max(1, preferencesStore.workerCount),
            folderStructure: preferencesStore.folderStructure,
            eventSuggestionMode: preferencesStore.smartEventSuggestionsEnabled ? .suggest : .off
        )
    }

    /// Photos imports pin the staging directory as the source; everything else
    /// mirrors the watched configuration (preference-driven, no profile name).
    private func makeConfiguration(from context: PhotosImportContext, mode: RunMode) -> RunConfiguration {
        RunConfiguration(
            mode: mode,
            sourcePath: context.stagingDirectoryURL.path,
            destinationPath: context.destinationPath,
            profileName: nil,
            verifyCopies: preferencesStore.verifyCopies,
            parallelTransferEnabled: preferencesStore.parallelTransferEnabled,
            workerCount: max(1, preferencesStore.workerCount),
            folderStructure: preferencesStore.folderStructure,
            eventSuggestionMode: preferencesStore.smartEventSuggestionsEnabled ? .suggest : .off,
            sourceDateHints: context.sourceDateHints,
            sourceAssetIdentifiers: context.assetIdentifiersByStagedPath
        )
    }

    /// Clears a pending watched import (Setup edits, source removal).
    func invalidateWatchedImportContext() {
        activeWatchedImportContext = nil
    }

    /// Clears a pending Photos import and deletes its staging directory.
    func invalidatePhotosImportContext() {
        discardPhotosImportContext()
    }

    /// Drops the pending Photos context and cleans up its staging directory so
    /// abandoned exports never accumulate on disk.
    private func discardPhotosImportContext() {
        photosImportEditedVersionCounts = nil
        guard let context = activePhotosImportContext else { return }
        cleanupPhotosStaging(context)
        activePhotosImportContext = nil
    }

    private static func pathsMatch(_ a: String, _ b: String) -> Bool {
        URL(fileURLWithPath: a).standardizedFileURL.path == URL(fileURLWithPath: b).standardizedFileURL.path
    }

    func confirmRunPrompt() {
        runSessionStore.confirmPrompt()
    }

    func confirmRunPromptStartFresh() {
        runSessionStore.confirmPromptStartFresh()
    }

    func dismissRunPrompt() {
        runSessionStore.dismissPrompt()
    }

    func cancelRun() {
        runSessionStore.cancelCurrentRun()
    }

    func openDestination() {
        // A run that failed while getting ready has a summary with no destination.
        // Open the folder the Run screen shows (`RunWorkspaceModel.destinationRoot`).
        let destination = runSessionStore.summary?.artifacts.destinationRoot ?? historyStore.destinationRoot
        finderService.openPath(
            destination.isEmpty ? runSessionStore.requestedConfiguration?.destinationPath ?? "" : destination
        )
    }

    func openReport() {
        guard let path = runSessionStore.summary?.artifacts.reportPath else { return }
        finderService.openPath(path)
    }

    func openLogsDirectory() {
        guard let path = runSessionStore.summary?.artifacts.logsDirectoryPath else { return }
        finderService.openPath(path)
    }

    func openSettingsWindow() {
        showSettingsWindowAction()
    }
}
