import Foundation
import XCTest
#if canImport(ChronoframeAppCore)
@testable import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
@testable import ChronoframeCore
#endif
@testable import ChronoframeApp

/// Folder access whose panels a step can answer.
@MainActor
protocol HeadlessFolderPanels: FolderAccessServicing {
    var nextChosenFolder: URL? { get set }
    var nextChosenFolders: [URL] { get set }
}

extension MockFolderAccessService: HeadlessFolderPanels {}

/// The app as it ships, without a window: a real `AppState` over the real organize, deduplicate
/// and Verify engines, on temporary folders. Only the system edge is faked: folder panels and
/// bookmarks, Finder, the Trash, PhotoKit, StoreKit and the licence (unlimited).
///
/// Every step goes through the method the views call, never below it, and waits on store state.
@MainActor
final class HeadlessAppHarness {
    let root: URL
    let library: URL
    let trash: URL
    private let state: URL
    let folderAccess: any HeadlessFolderPanels
    let finder = MockFinderService()
    let profiles = MockProfilesRepository()
    let defaults: UserDefaults
    let appState: AppState
    private let suiteName: String
    /// False for a relaunched harness, which shares the first one's folders and preferences.
    private let ownsFolders: Bool
    /// Under the app's own staging root, so staged paths are recognised as staged, in a folder
    /// of its own, so clearing it at launch touches nothing else.
    private let dropStaging = DroppedItemStager.stagingRoot
        .appendingPathComponent("headless-\(UUID().uuidString)", isDirectory: true)

    var photosStagingParent: URL { state.appendingPathComponent("photos_import_staging", isDirectory: true) }
    var runStore: RunSessionStore { appState.runSessionStore }
    var dedupe: DeduplicateSessionStore { appState.deduplicateSessionStore }

    /// `panels` stands in for the folder panels and bookmarks (the mock by default);
    /// `relaunching` opens the app again over the same folders and preferences, as after quitting.
    init(panels: (any HeadlessFolderPanels)? = nil, relaunching previous: HeadlessAppHarness? = nil) throws {
        folderAccess = panels ?? MockFolderAccessService()
        root = previous?.root ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("Headless-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        ownsFolders = previous == nil
        library = root.appendingPathComponent("Library", isDirectory: true)
        trash = root.appendingPathComponent("Trash", isDirectory: true)
        state = root.appendingPathComponent("State", isDirectory: true)
        if ownsFolders {
            for folder in [library, trash, state] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }
        let state = self.state
        let trash = self.trash

        suiteName = previous?.suiteName ?? temporaryDefaultsSuiteName("Headless")
        defaults = UserDefaults(suiteName: suiteName)!
        if previous == nil {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let preferences = PreferencesStore(defaults: defaults)
        let profiles = self.profiles
        let historyStore = HistoryStore(trashItem: { url in
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
        })
        let runLogStore = RunLogStore(capacity: 500)
        let organizer = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(), profilesRepository: profiles
        )
        let deduplicateEngine = NativeDeduplicateEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            executor: DeduplicateExecutor(fileOperations: HeadlessTrash(root: trash))
        )
        let photos = HeadlessPhotosLibrary()
        let guardianState: @Sendable (GuardianLibraryIdentity) -> URL = {
            state.appendingPathComponent("guardian/\($0.libraryUUID)", isDirectory: true)
        }
        let entitlement = EntitlementStore(
            storeKit: HeadlessStoreKit(),
            appTransactionClient: HeadlessAppTransaction(),
            defaults: defaults
        )
        let verifyStore = GuardianVerifyStore(
            engine: SwiftGuardianVerifyEngine(
                probe: GuardianLibraryProbe(),
                receiptReader: GuardianVerifyReceiptReader(),
                clock: { Date() },
                stateDirectory: guardianState
            ),
            schedulePersistence: GuardianVerifyFileSchedulePersistence(stateDirectory: guardianState)
        )

        appState = AppState(
            preferencesStore: preferences,
            setupStore: SetupStore(),
            runLogStore: runLogStore,
            historyStore: historyStore,
            runSessionStore: RunSessionStore(engine: organizer, logStore: runLogStore, historyStore: historyStore),
            deduplicateSessionStore: DeduplicateSessionStore(
                engine: deduplicateEngine,
                runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: defaults),
                reviewSnapshotStore: DeduplicateReviewFileSnapshotStore(
                    directory: state.appendingPathComponent("dedupe_reviews", isDirectory: true)
                )
            ),
            photosImportStore: PhotosImportStore(
                access: AppStatePhotosAccessStub(),
                catalog: photos,
                exporter: photos,
                stagingParentURL: state.appendingPathComponent("photos_import_staging", isDirectory: true)
            ),
            mediaLookupStore: MediaLookupStore(index: {
                try MediaLookupIndex(url: state.appendingPathComponent("lookup/index.db"))
            }),
            guardianStore: GuardianStore(
                engine: SwiftGuardianEngine(stateDirectoryProvider: guardianState),
                schedulePersistence: AppTestSchedulePersistence()
            ),
            verifyStore: verifyStore,
            deduplicateFolderRulesStore: DeduplicateFolderRulesFileStore(
                directory: state.appendingPathComponent("dedupe_folder_rules", isDirectory: true)
            ),
            folderAccessService: folderAccess,
            finderService: finder,
            profilesRepository: profiles,
            watchedSourcesRepository: WatchedSourcesRepository(
                databaseURL: state.appendingPathComponent("watched_sources.db")
            ),
            droppedItemStager: DroppedItemStager(stagingRoot: dropStaging),
            isAppStoreChannel: false,
            entitlementStore: entitlement,
            volumeClassifier: AppStateHarness.localClassifier,
            identityDefaults: defaults,
            showSettingsWindowAction: {}
        )
    }

    func destroy() {
        appState.stopWatchingSources()
        try? FileManager.default.removeItem(at: dropStaging)
        guard ownsFolders else { return }
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Folders on disk

    /// A folder of the person's own, beside the library.
    @discardableResult
    func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    func photo(_ name: String, in folder: URL, seed: UInt64) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try headlessJPEG(seed: seed).write(to: url)
        return url
    }

    // MARK: - Waiting

    func wait(
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        until condition: @escaping @MainActor () -> Bool
    ) async throws {
        let met = await waitForCondition(timeoutNanoseconds: 30_000_000_000, condition)
        if !met {
            let detail = "status \(runStore.status), dedupe \(dedupe.status), "
                + "message \(appState.transientErrorMessage ?? "none"), "
                + "run error \(runStore.lastErrorMessage ?? "none"), dedupe error \(dedupe.lastErrorMessage ?? "none")"
            XCTFail("Timed out waiting for \(what): \(detail)", file: file, line: line)
            throw AppTestFailure.expectedFailure("Timed out waiting for \(what)")
        }
    }

    /// A finished run reloads History, which holds the library's lock for a moment. A person
    /// cannot click the next thing that fast; a test can.
    func waitUntilTheLibraryIsFree(file: StaticString = #filePath, line: UInt = #line) async throws {
        let candidate = [
            appState.setupStore.destinationPath,
            appState.historyStore.destinationRoot,
            library.path,
        ].first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? library.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return
        }
        let activeDestination = URL(fileURLWithPath: candidate, isDirectory: true)
        try await wait("the library's lock", file: file, line: line) {
            guard let lease = try? DestinationOperationLock.acquire(
                destinationRoot: activeDestination, surface: "test", operation: "settle"
            ) else { return false }
            lease.release()
            return true
        }
    }

    // MARK: - Organize steps

    func chooseSources(_ folders: [URL]) async throws {
        folderAccess.nextChosenFolders = folders
        await appState.chooseSourceFolder()
        try await wait("the source folders") { !self.appState.setupStore.sourcePath.isEmpty }
    }

    func chooseDestination(_ folder: URL) async throws {
        folderAccess.nextChosenFolder = folder
        await appState.chooseDestinationFolder()
        try await wait("the destination") { self.appState.setupStore.destinationPath == folder.path }
    }

    /// Setup's Preview button.
    func preview() async throws {
        try await waitUntilTheLibraryIsFree()
        await appState.startPreview(fromSetup: true)
        try await finishPreview()
    }

    /// Rebuild Preview, and the Run screen's Preview.
    func rebuildPreview() async throws {
        try await waitUntilTheLibraryIsFree()
        await appState.startPreview()
        try await finishPreview()
    }

    /// Waits for a preview started by any entry point, and loads its rows as the Run screen does.
    func finishPreview() async throws {
        try await wait("the preview") { [.dryRunFinished, .failed].contains(self.runStore.status) }
        XCTAssertEqual(runStore.status, .dryRunFinished, runStore.lastErrorMessage ?? "")
        await appState.loadPreviewReviewForCurrentRun()
    }

    /// Start Copying, and Start Copying in the confirmation.
    func copy() async throws {
        try await waitUntilTheLibraryIsFree()
        await appState.startTransfer()
        try await wait("the copy confirmation") { self.runStore.prompt != nil || self.runStore.status == .failed }
        appState.confirmRunPrompt()
        try await wait("the copy") {
            [.finished, .nothingToCopy, .failed, .cancelled].contains(self.runStore.status)
        }
        // The completion sink settles imports, and History reloads, a moment later.
        try await wait("the run to be recorded") {
            !self.appState.hasActivePhotosImport && !self.appState.hasActiveWatchedImport
        }
    }

    /// The newest History entry of a kind, as the History screen lists it: it reads the folder
    /// when it appears, and again if a run's own reload was still holding it.
    func historyEntry(_ kind: RunHistoryEntryKind, file: StaticString = #filePath, line: UInt = #line) async throws -> RunHistoryEntry {
        var found: RunHistoryEntry?
        for _ in 0..<200 where found == nil {
            try await waitUntilTheLibraryIsFree(file: file, line: line)
            await appState.historyStore.loadEntries()
            found = appState.historyStore.entries.filter { $0.kind == kind }.max { $0.createdAt < $1.createdAt }
            if found == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        }
        return try XCTUnwrap(
            found, "no \(kind) in History: \(appState.historyStore.lastRefreshError ?? "no error")", file: file, line: line
        )
    }

    /// Undo on a History row, for a copy or a layout change.
    func undoFromHistory(_ entry: RunHistoryEntry) async throws {
        try await finishARun("the undo") { appState.revertHistoryEntry(entry) }
    }

    /// Settings' Reorganize Destination Now.
    func reorganize(to structure: FolderStructure) async throws {
        appState.preferencesStore.folderStructure = structure
        try await finishARun("the layout change") { appState.reorganizeDestination(targetStructure: structure) }
    }

    /// Starts a run that has no confirmation and waits for its own completion: an undone layout
    /// change ends in the same status as the change, so the status alone says nothing.
    private func finishARun(_ what: String, _ start: () -> Void) async throws {
        try await waitUntilTheLibraryIsFree()
        let before = runStore.lastRunCompletion?.runToken
        start()
        try await wait(what) {
            self.runStore.lastRunCompletion?.runToken != before && !self.runStore.isRunning
        }
    }

    // MARK: - Deduplicate steps

    func scanForDuplicates() async throws {
        appState.startDeduplicateScan()
        try await wait("the duplicate scan") {
            self.dedupe.status == .readyToReview || self.dedupeFailed
        }
    }

    /// Accept the suggestions, then Clean Up and its confirmation.
    func acceptSuggestionsAndCleanUp() async throws {
        for cluster in dedupe.clusters {
            dedupe.acceptSuggestionsForCluster(cluster)
        }
        _ = dedupe.prepareReviewedCommitPlan()
        appState.commitDeduplicateDecisions()
        try await wait("the cleanup") { self.dedupe.status == .completed || self.dedupeFailed }
    }

    /// The same, where the list of protected folders may be holding removal back.
    func acceptSuggestionsAndCleanUpIfAllowed() async throws {
        guard dedupe.protectionBlock == nil else { return }
        try await acceptSuggestionsAndCleanUp()
    }

    var dedupeFailed: Bool {
        if case .failed = dedupe.status { return true }
        return false
    }

    // MARK: - Screens

    var runModel: RunWorkspaceModel {
        RunWorkspaceModel(
            runSessionStore: runStore,
            runLogStore: appState.runLogStore,
            historyStore: appState.historyStore,
            canStartRun: appState.canStartRun,
            previewReviewStore: appState.previewReviewStore,
            photosEditedVersionCounts: appState.photosImportEditedVersionCounts
        )
    }

    /// The destination's screen, as the main window shows it.
    func screen(_ destination: SidebarDestination) -> HeadlessScreen {
        HeadlessScreen(RootSplitView.screen(for: destination, appState: appState))
    }
}
