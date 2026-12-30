import AppKit
import Combine
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import UniformTypeIdentifiers

@MainActor
final class AppState: ObservableObject {
    private static let deduplicateDestinationBookmarkKey = "deduplicate.destination"
    private static let guardianMirrorBookmarkKey = "guardian.mirror"
    static let verifyBookmarkKey = "verify.library"
    /// The Verify folder's library UUID, kept apart from its path so a rename or
    /// move keeps the folder's record.
    static let verifyLibraryUUIDKey = "verify.libraryUUID"
    /// Library UUID by file-system identity of the folder (volume + inode), so a
    /// folder keeps its record through a rename and a different folder created at an
    /// old path never inherits it.
    static let verifyFolderIdentitiesKey = "verify.libraryUUIDsByFolder"

    @Published var selection: SidebarDestination
    @Published var organizeSubSelection: OrganizeSubSection
    @Published var settingsSelection: SettingsTab
    @Published var transientErrorMessage: String?

    var preferencesStore: PreferencesStore
    var setupStore: SetupStore
    var runLogStore: RunLogStore
    var historyStore: HistoryStore
    var runSessionStore: RunSessionStore
    var previewReviewStore: PreviewReviewStore
    var libraryHealthStore: LibraryHealthStore
    var deduplicateSessionStore: DeduplicateSessionStore
    /// Where the protected-folder list for the Deduplicate folder lives (C-08). Injected so tests
    /// never read or write the real Application Support.
    let deduplicateFolderRulesStore: any DeduplicateFolderRulesStoring
    /// The list as last resolved against the disk: absolute folders plus anything that stops
    /// removal (a missing or unchecked folder, an unreadable list).
    @Published private(set) var deduplicateFolderRules = ResolvedDeduplicateFolderRules(
        protectedFolders: [],
        preferredFolders: [],
        problems: []
    )
    var watchedSourcesStore: WatchedSourcesStore
    var photosImportStore: PhotosImportStore
    /// Find a Photo's cross-copy file-name lookup (FAA C-06).
    let mediaLookupStore: MediaLookupStore
    let guardianStore: GuardianStore
    let verifyStore: GuardianVerifyStore
    let nasWorkspaceStore: NASWorkspaceStore

    /// Entitlement composed with the trial ledger.
    ///
    /// Created lazily and deliberately NOT refreshed at launch: refreshing calls
    /// StoreKit. The License tab and metered workspaces drive the first refresh.
    /// UI tests may inject a deterministic store so the metered variants can be
    /// audited without an App Store account.
    private let trialStatusStoreOverride: TrialStatusStore?
    private(set) lazy var trialStatusStore: TrialStatusStore = trialStatusStoreOverride
        ?? TrialStatusStore(
            ledger: TrialComposition.ledger,
            bookkeepingAvailable: TrialComposition.isReadable
        )

    /// Channel identity is a value on the app state so UI tests can render the
    /// Mac App Store presentation without compiling or signing a store build.
    let isAppStoreChannel: Bool
    /// Shared by Settings, the operation paywall and allowance observation.
    /// Tests inject a StoreKit fake; production uses the composition-root store.
    let entitlementStore: EntitlementStore
    private let trialEntitlementResolver: @MainActor () async -> TrialEntitlementSnapshot

    let folderAccessService: any FolderAccessServicing
    private let finderService: any FinderServicing
    private let profilesRepository: any ProfilesRepositorying
    private let watchedSourcesRepository: any WatchedSourcesRepositorying
    private let droppedItemStager: DroppedItemStager
    private let showSettingsWindowAction: @MainActor () -> Void
    private let volumeClassifier: NASVolumeClassifier
    /// Where Verify's and Guardian's per-folder record IDs are kept. Tests pass a suite in a
    /// temporary folder, because `CFFIXED_USER_HOME` does not move `.standard`.
    let identityDefaults: UserDefaults
    /// Whether Choose Folders may open as the two-question guided setup. UI-test scenarios that
    /// show another screen turn it off.
    let guidedSetupEligible: Bool
    /// Keeps the trial status in step with the entitlement (T16).
    private var trialStatusObservation: AnyCancellable?
    /// Writes a pending Deduplicate review save before the app quits.
    private var terminationObserver: NSObjectProtocol?
    /// Re-reads the protected-folder list when the app comes back to the front, so a folder
    /// renamed in Finder is noticed before the next removal.
    private var activationObserver: NSObjectProtocol?
    private var volumeMountObserver: NSObjectProtocol?
    private var volumeUnmountObserver: NSObjectProtocol?
    /// Resets any non-committing Deduplicate review and stale Guardian report when the shared Organize destination changes (INV-23/24/25/35).
    private var setupDestinationObserver: AnyCancellable?
    private var historyDestinationObserver: AnyCancellable?
    private var lastObservedSetupDestinationPath: String = ""
    /// Invalidates a finished preview when Settings or Setup inputs change (CF-30).
    private var previewInvalidationObservers: Set<AnyCancellable> = []
    /// Prevents overlapping preview and copy starts across the folder check and
    /// `previewReviewStore.resetAfterPendingWrites()` (INV-19).
    private var isStartingRun = false
    /// Verify's scheduled-check triggers: the app becoming active and an hourly tick.
    var verifyActiveObserver: NSObjectProtocol?
    var verifyTickTask: Task<Void, Never>?
    private var lastObservedEntitlement: EntitlementState?
    private(set) lazy var bookmarkPathResolver = BookmarkPathResolver(
        preferencesStore: preferencesStore,
        folderAccessService: folderAccessService
    )
    private lazy var recentDeduplicateBookmarks = DeduplicateRecentFolderBookmarks(
        preferencesStore: preferencesStore,
        folderAccessService: folderAccessService
    )
    private lazy var setupCoordinator = SetupCoordinator(
        preferencesStore: preferencesStore,
        setupStore: setupStore,
        historyStore: historyStore,
        folderAccessService: folderAccessService,
        profilesRepository: profilesRepository,
        droppedItemStager: droppedItemStager,
        bookmarkPathResolver: bookmarkPathResolver,
        navigate: { [weak self] route in
            self?.navigate(to: route)
        },
        setTransientErrorMessage: { [weak self] message in
            self?.transientErrorMessage = message
        },
        isRunActive: { [weak self] in
            guard let self else { return false }
            return self.isRunInProgress
        },
        isImportPending: { [weak self] in
            guard let self else { return false }
            return self.hasActiveWatchedImport || self.hasActivePhotosImport
        }
    )
    private lazy var runCoordinator = RunCoordinator(
        preferencesStore: preferencesStore,
        setupStore: setupStore,
        historyStore: historyStore,
        runSessionStore: runSessionStore,
        finderService: finderService,
        showSettingsWindowAction: showSettingsWindowAction,
        navigate: { [weak self] route in
            self?.navigate(to: route)
        },
        canStartRun: { [weak self] in
            self?.canStartRun ?? false
        },
        makeSecurityScope: { [weak self] _ in
            self?.organizeSecurityScope()
        },
        makeWatchedImportSecurityScope: { [weak self] context in
            self?.watchedImportSecurityScope(for: context)
        },
        makePhotosImportSecurityScope: { [weak self] context in
            self?.photosImportSecurityScope(for: context)
        },
        cleanupPhotosStaging: { [weak self] context in
            guard let self else { return }
            let scope = self.photosImportSecurityScope(for: context)
            guard self.photosImportStore.cleanupStaging(for: context) == .undetermined else {
                scope?.close()
                return
            }
            // The folder access stays open for the later looks.
            Task { @MainActor [photosImportStore] in
                await photosImportStore.retryCleanupStaging(for: context)
                scope?.close()
            }
        },
        reportTransientError: { [weak self] message in
            self?.transientErrorMessage = message
        }
    )
    private lazy var sourceWatchCoordinator = makeSourceWatchCoordinator()

    /// Built in a factory method with the closures as separate local
    /// bindings: Swift 6.0.3's SILGen crashes (signal 10) emitting a
    /// lazy-var getter whose initializer is one giant call expression
    /// with this many inline closures.
    private func makeSourceWatchCoordinator() -> SourceWatchCoordinator {
        let deduplicateDestinationPath: @MainActor () -> String = { [weak self] in
            self?.deduplicateDestinationPath ?? ""
        }
        let activeDestinationBookmarkKeys: @MainActor () -> [String] = { [weak self] in
            self?.activeDestinationBookmarkKeys() ?? []
        }
        let startImportPreview: @MainActor (WatchedImportContext) async -> Void = { [weak self] context in
            guard let self else { return }
            guard !self.deduplicateSessionStore.isWorking else {
                self.transientErrorMessage = String(localized: "Finish the duplicate cleanup before organizing.", bundle: .module)
                return
            }
            await self.previewReviewStore.resetAfterPendingWrites()
            await self.runCoordinator.startPreview(importContext: context)
        }
        let invalidateImportContext: @MainActor () -> Void = { [weak self] in
            self?.runCoordinator.invalidateWatchedImportContext()
        }
        let reportTransientError: @MainActor (String) -> Void = { [weak self] message in
            self?.transientErrorMessage = message
        }
        let noteFollowedFolder: @MainActor (String, String) -> Void = { [weak self] from, to in
            self?.bookmarkPathResolver.noteIfFollowed(from: from, to: to)
        }

        return SourceWatchCoordinator(
            store: watchedSourcesStore,
            preferencesStore: preferencesStore,
            setupStore: setupStore,
            runSessionStore: runSessionStore,
            folderAccessService: folderAccessService,
            repository: watchedSourcesRepository,
            deduplicateDestinationPath: deduplicateDestinationPath,
            activeDestinationBookmarkKeys: activeDestinationBookmarkKeys,
            startImportPreview: startImportPreview,
            invalidateImportContext: invalidateImportContext,
            reportTransientError: reportTransientError,
            noteFollowedFolder: noteFollowedFolder
        )
    }
    private lazy var historyCoordinator = HistoryCoordinator(
        preferencesStore: preferencesStore,
        setupStore: setupStore,
        historyStore: historyStore,
        runSessionStore: runSessionStore,
        deduplicateSessionStore: deduplicateSessionStore,
        finderService: finderService,
        navigate: { [weak self] route in
            self?.navigate(to: route)
        },
        reportTransientError: { [weak self] message in
            self?.transientErrorMessage = message
        },
        makeSecurityScopeForDestination: { [weak self] destinationRoot in
            self?.destinationSecurityScope(destinationRoot: destinationRoot)
        },
        replaceSources: { [weak self] path in
            await self?.setupCoordinator.replaceSources(withPath: path)
        }
    )

    private var menuBarManager: MenuBarStatusManager?

    convenience init() {
        let preferencesStore = PreferencesStore()
        let profilesRepository = ProfilesRepository()
        let folderAccessService = FolderAccessService()
        let finderService = FinderService()
        let setupStore = SetupStore(
            sourcePath: preferencesStore.lastManualSourcePath,
            destinationPath: preferencesStore.lastManualDestinationPath,
            selectedProfileName: preferencesStore.lastSelectedProfileName
        )
        let runLogStore = RunLogStore(capacity: preferencesStore.logBufferCapacity)
        let historyStore = HistoryStore()
        let engine: any OrganizerEngine = SwiftOrganizerEngine(
            authorizer: TrialComposition.authorizer,
            refunder: TrialComposition.refunder,
            profilesRepository: profilesRepository
        )
        let runSessionStore = RunSessionStore(engine: engine, logStore: runLogStore, historyStore: historyStore)
        let libraryHealthStore = LibraryHealthStore()
        let deduplicateEngine = NativeDeduplicateEngine(
            authorizer: TrialComposition.authorizer,
            refunder: TrialComposition.refunder
        )
        let deduplicateSessionStore = DeduplicateSessionStore(engine: deduplicateEngine)

        self.init(
            preferencesStore: preferencesStore,
            setupStore: setupStore,
            runLogStore: runLogStore,
            historyStore: historyStore,
            runSessionStore: runSessionStore,
            previewReviewStore: nil,
            libraryHealthStore: libraryHealthStore,
            deduplicateSessionStore: deduplicateSessionStore,
            folderAccessService: folderAccessService,
            finderService: finderService,
            profilesRepository: profilesRepository,
            restoreBookmarksDuringBootstrap: Self.productionRestoresBookmarksDuringBootstrap
        )
    }

    static let productionRestoresBookmarksDuringBootstrap = true

    init(
        route: AppRoute = .organize(.setup),
        preferencesStore: PreferencesStore,
        setupStore: SetupStore,
        runLogStore: RunLogStore,
        historyStore: HistoryStore,
        runSessionStore: RunSessionStore,
        previewReviewStore: PreviewReviewStore? = nil,
        libraryHealthStore: LibraryHealthStore? = nil,
        deduplicateSessionStore: DeduplicateSessionStore? = nil,
        watchedSourcesStore: WatchedSourcesStore? = nil,
        photosImportStore: PhotosImportStore? = nil,
        mediaLookupStore: MediaLookupStore? = nil,
        guardianStore: GuardianStore? = nil,
        verifyStore: GuardianVerifyStore? = nil,
        deduplicateFolderRulesStore: any DeduplicateFolderRulesStoring = DeduplicateFolderRulesFileStore(),
        folderAccessService: any FolderAccessServicing,
        finderService: any FinderServicing,
        profilesRepository: any ProfilesRepositorying,
        watchedSourcesRepository: (any WatchedSourcesRepositorying)? = nil,
        droppedItemStager: DroppedItemStager = DroppedItemStager(),
        performInitialBootstrap: Bool = true,
        restoreBookmarksDuringBootstrap: Bool = true,
        trialStatusStore: TrialStatusStore? = nil,
        isAppStoreChannel: Bool = TrialComposition.isMacAppStoreBuild,
        entitlementStore: EntitlementStore? = nil,
        trialEntitlementResolver: (@MainActor () async -> TrialEntitlementSnapshot)? = nil,
        volumeClassifier: NASVolumeClassifier = .live,
        guidedSetupEligible: Bool = true,
        identityDefaults: UserDefaults = .standard,
        showSettingsWindowAction: @escaping @MainActor () -> Void = {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    ) {
        // Skipped under XCTest (RuntimePaths ignores $HOME); App Intents call the same entry point.
        NASStartup.configureForApp()
        self.selection = route.sidebar
        self.organizeSubSelection = route.organizeSubSection ?? .setup
        self.settingsSelection = .general
        self.transientErrorMessage = nil
        self.preferencesStore = preferencesStore
        self.setupStore = setupStore
        self.runLogStore = runLogStore
        self.historyStore = historyStore
        self.runSessionStore = runSessionStore
        self.previewReviewStore = previewReviewStore ?? PreviewReviewStore()
        self.libraryHealthStore = libraryHealthStore ?? LibraryHealthStore()
        self.deduplicateSessionStore = deduplicateSessionStore ?? DeduplicateSessionStore(engine: NativeDeduplicateEngine(
            authorizer: TrialComposition.authorizer,
            refunder: TrialComposition.refunder
        ))
        self.deduplicateFolderRulesStore = deduplicateFolderRulesStore
        self.watchedSourcesStore = watchedSourcesStore ?? WatchedSourcesStore()
        self.photosImportStore = photosImportStore ?? AppState.makePhotosImportStore()
        let mediaLookupStore = mediaLookupStore ?? AppState.makeMediaLookupStore()
        self.mediaLookupStore = mediaLookupStore
        self.guardianStore = guardianStore ?? GuardianStore(engine: SwiftGuardianEngine(), notifier: GuardianUserNotifier())
        self.verifyStore = verifyStore
            ?? GuardianVerifyStore(engine: SwiftGuardianVerifyEngine(), notifier: GuardianUserNotifier())
        self.nasWorkspaceStore = NASWorkspaceStore(
            engine: SwiftNASAssessmentEngine(),
            registry: NASLibraryRegistry(),
            folderAccess: folderAccessService
        )
        self.trialStatusStoreOverride = trialStatusStore
        self.isAppStoreChannel = isAppStoreChannel
        let entitlementStore = entitlementStore ?? TrialComposition.entitlementStore
        self.entitlementStore = entitlementStore
        self.trialEntitlementResolver = trialEntitlementResolver ?? {
            await entitlementStore.resolveIfNeeded()
            return TrialEntitlementSnapshot(state: entitlementStore.state, accountKey: entitlementStore.ledgerAccountKey)
        }
        self.folderAccessService = folderAccessService
        self.finderService = finderService
        self.profilesRepository = profilesRepository
        self.watchedSourcesRepository = watchedSourcesRepository ?? WatchedSourcesRepository()
        self.droppedItemStager = droppedItemStager
        self.showSettingsWindowAction = showSettingsWindowAction
        self.volumeClassifier = volumeClassifier
        self.guidedSetupEligible = guidedSetupEligible
        self.identityDefaults = identityDefaults
        self.previewReviewStore.setDestinationScopeProvider { [weak self] destinationRoot in
            self?.destinationSecurityScope(destinationRoot: destinationRoot)
        }
        // History and the lookup index load on their own (at launch, on a
        // destination change), so they never mount a share (CF-25).
        self.historyStore.setDestinationScopeProvider { [weak self] destinationRoot in
            self?.destinationSecurityScope(destinationRoot: destinationRoot, mounting: .never)
        }
        mediaLookupStore.setDestinationScopeProvider { [weak self] destinationRoot in
            self?.destinationSecurityScope(destinationRoot: destinationRoot, mounting: .never)
        }
        // History keeps its destination scope open while this runs, so the
        // lookup index reads the same receipts and records History just listed.
        self.deduplicateSessionStore.onRunRecorded = { [weak self] folderPath, records in
            self?.recentDeduplicateBookmarks.remember(folderPath: folderPath, keeping: records)
        }
        self.deduplicateSessionStore.onRevertFinished = { [weak historyStore = self.historyStore] in
            Task { await historyStore?.loadEntries() }
        }
        self.deduplicateSessionStore.onCommitFinished = self.deduplicateSessionStore.onRevertFinished
        self.historyStore.onEntriesLoaded = { [weak mediaLookupStore] entries, destinationRoot in
            await mediaLookupStore?.ingest(from: entries, destinationRoot: destinationRoot)
        }

        // Supply the reconciler T5 left unwired. `DestinationRecovery` pairs
        // filesystem recovery with settling any trial reservation the recovered
        // run left open; without a provider that second half is skipped.
        //
        // Keep the pairing at the composition root so every recovery path also
        // settles any reservation whose filesystem work survived interruption.
        TrialComposition.installReconciler()

        observeEntitlementForTrialStatus()

        // No queue: the notification is posted on the main thread and the flush
        // must finish before termination continues.
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.deduplicateSessionStore.flushPendingReviewSave()
                self?.photosImportStore.flushPendingProgress()
            }
        }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Passive re-read: never mount a share for it (CF-25). An
                // unreadable list pauses removal until a scan or commit reads it.
                self?.refreshDeduplicateFolderRulesIfChanged(mounting: .never)
                self?.scheduleSourceReachabilityRecheck()
            }
        }
        // The card asks the person to plug the drive in, which does not bring the app to the
        // front, so the list is read again when a volume appears.
        volumeMountObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshDeduplicateFolderRulesIfChanged(mounting: .never)
                self?.scheduleSourceReachabilityRecheck()
            }
        }
        volumeUnmountObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didUnmountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleSourceReachabilityRecheck()
            }
        }
        // INV-35: when Deduplicate shares the Organize destination, switching
        // Setup's destination must reset any non-committing review for the old
        // folder so the new folder's rules can never strip protection from it.
        lastObservedSetupDestinationPath = setupStore.destinationPath
        setupDestinationObserver = setupStore.$destinationPath
            .dropFirst()
            .sink { [weak self] newDestination in
                guard let self else { return }
                let previous = self.lastObservedSetupDestinationPath
                self.lastObservedSetupDestinationPath = newDestination
                let effective = newDestination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? self.historyStore.destinationRoot
                    : newDestination
                // INV-23/24/25: switching Organize destination without re-scanning in
                // Guardian must immediately clear Library A's report and restore plan.
                self.guardianStore.syncLibraryRoot(
                    effective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? nil
                        : URL(fileURLWithPath: effective, isDirectory: true)
                )
                guard !self.hasDedicatedDeduplicateDestinationPath else { return }
                if !previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let scanRoot = self.deduplicateSessionStore.activeScanDestinationPath,
                   DeduplicateSessionStore.sameFolderPath(scanRoot, previous)
                {
                    self.deduplicateSessionStore.resetIfDestinationChanged(to: effective)
                }
                // `deduplicateDestinationPath` still reads the old value here (willSet), so name
                // the root: the held review's folder when there is one, else the new folder.
                self.loadDeduplicateFolderRules(
                    alwaysApply: true,
                    rootOverride: self.deduplicateSessionStore.activeScanDestinationPath ?? effective,
                    mounting: .never
                )
            }
        historyDestinationObserver = historyStore.$destinationRoot
            .dropFirst()
            .sink { [weak self] newHistoryRoot in
                guard let self else { return }
                guard self.setupStore.destinationPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                self.guardianStore.syncLibraryRoot(
                    newHistoryRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? nil
                        : URL(fileURLWithPath: newHistoryRoot, isDirectory: true)
                )
            }

        observePreviewInvalidation()

        if performInitialBootstrap {
            setupCoordinator.bootstrap(restoreBookmarks: restoreBookmarksDuringBootstrap)
            restoreDeduplicateDestinationBookmark()
            restoreVerifyFolder(mounting: .never)
            reportTrashedFolders()
            reportFollowedFolders()
            recoverInterruptedMutationsAfterBootstrap()
            self.photosImportStore.refreshResumableImport(destination: currentDestinationCapture())
        }
        // After launch, one move can be found in the middle of a change that sets its own
        // message, so it is reported once that is done.
        bookmarkPathResolver.onFollowedFolder = { [weak self] in
            Task { @MainActor in self?.reportFollowedFolders() }
        }
        self.menuBarManager = MenuBarStatusManager(appState: self)
    }

    private func scheduleSourceReachabilityRecheck() {
        Task { @MainActor [weak self] in
            await self?.recheckSourceReachability()
        }
    }

    private func reportTrashedFolders() {
        let listed = Set(setupStore.unreachableSources.map(\.path))
        let messages = bookmarkPathResolver.takeTrashedFolderPaths().map { path in
            UnreachableSourceText.trashedMessage(path: path, isListed: listed.contains(path))
        }
        addTransientMessages(messages)
    }

    /// Says where each moved or renamed folder is now (chronoframe-planning#170).
    private func reportFollowedFolders() {
        addTransientMessages(bookmarkPathResolver.takeFollowedFolders().map(\.message))
    }

    /// Keeps what was already said, such as an overlapping folder.
    private func addTransientMessages(_ messages: [String]) {
        guard !messages.isEmpty else { return }
        transientErrorMessage = ([transientErrorMessage].compactMap { $0 } + messages).joined(separator: "\n")
    }

    private func recoverInterruptedMutationsAfterBootstrap() {
        let paths = Set([
            setupStore.destinationPath,
            deduplicateDestinationPath,
        ].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        for path in paths {
            let scope = destinationSecurityScope(destinationRoot: path, mounting: .never)
            let root = URL(fileURLWithPath: path, isDirectory: true)
            // Taking the lock creates the folder's log directory, so a folder
            // that isn't there is left for a later pass, never created.
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                scope?.close()
                continue
            }
            do {
                let lease = try DestinationOperationLock.acquire(
                    destinationRoot: root,
                    surface: "app launch",
                    operation: "recovery"
                )
                _ = DestinationRecovery.recoverAndReconcile(destinationRoot: root)
                if GuardianCapability.isEnabled,
                   let guardianUUID = identityDefaults.string(forKey: "guardian.libraryUUID." + path) {
                    let stateDirectory = GuardianPaths.stateDirectory(
                        for: GuardianLibraryIdentity(libraryUUID: guardianUUID)
                    )
                    _ = try GuardianRestoreExecutor().recoverPendingRestoresLocked(
                        in: stateDirectory,
                        libraryRoot: root
                    )
                }
                lease.release()
            } catch is DestinationBusyError {
                // A live process owns the destination. Its journal remains
                // intact and recovery will be retried on history refresh.
            } catch {
                transientErrorMessage = UserFacingErrorMessage.message(for: error, context: .history)
            }
            scope?.close()
        }
        // With no Setup destination, Guardian protects the History root, which the
        // pass above does not visit (INV-25).
        if GuardianCapability.isEnabled,
           let path = Self.guardianOnlyRecoveryPath(guardianLibraryPath: guardianLibraryPath, alreadyRecovered: paths) {
            recoverInterruptedGuardianRestores(atPath: path)
        }
    }

    /// The Guardian library that needs its own launch-time restore recovery, or nil
    /// when there is none or the destination recovery pass already covers it.
    nonisolated static func guardianOnlyRecoveryPath(guardianLibraryPath: String, alreadyRecovered: Set<String>) -> String? {
        let path = guardianLibraryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, !alreadyRecovered.contains(path) else { return nil }
        return path
    }

    /// Guardian restore recovery only: puts back originals an interrupted restore
    /// left in quarantine. Organize recovery is not run here.
    private func recoverInterruptedGuardianRestores(atPath path: String) {
        guard let guardianUUID = identityDefaults.string(forKey: "guardian.libraryUUID." + path) else { return }
        let scope = destinationSecurityScope(destinationRoot: path, mounting: .never)
        defer { scope?.close() }
        let stateDirectory = GuardianPaths.stateDirectory(for: GuardianLibraryIdentity(libraryUUID: guardianUUID))
        do {
            _ = try GuardianRestoreExecutor().recoverPendingRestores(
                in: stateDirectory,
                libraryRoot: URL(fileURLWithPath: path, isDirectory: true)
            )
        } catch is DestinationBusyError {
            // Another process holds the library; the next restore recovers it.
        } catch {
            transientErrorMessage = UserFacingErrorMessage.message(for: error, context: .history)
        }
    }

    var canStartRun: Bool {
        hasActiveWatchedImport
            || hasActivePhotosImport
            || canStartSetupRun
    }

    /// Whether Setup's own folders can be previewed or copied. An import carries
    /// its own source, so this is separate from `canStartRun`.
    var canStartSetupRun: Bool {
        CommandEnablement.hasRunnableFolders(
            usingProfile: setupStore.usingProfile,
            sourcePath: setupStore.sourcePath,
            destinationPath: setupStore.destinationPath,
            hasUnreachableSource: !setupStore.blockingUnreachableSources.isEmpty
        )
    }

    /// Why Setup's folders can't be previewed or copied: a listed folder can't
    /// be reached (chronoframe-planning#127).
    var unreachableSourceMessage: String? {
        UnreachableSourceText.blockMessage(setupStore.blockingUnreachableSources)
    }

    /// What the Fix Camera Clock sheet needs to preview the folders a correction
    /// would use. nil until a destination is known. Destination, source and
    /// folder structure are the ones the loaded preview was planned with (a
    /// watched-source or Photos import plans from its own source, and Setup may
    /// have changed since); Setup and Settings are only the fallback.
    var batchClockContext: BatchClockContext? {
        let destination = (previewReviewStore.destinationRoot ?? setupStore.destinationPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !destination.isEmpty else { return nil }
        return BatchClockContext(
            sourceRoot: (previewReviewStore.sourceRoot ?? setupStore.sourcePath)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            destinationRoot: destination,
            folderStructure: previewReviewStore.folderStructure ?? preferencesStore.folderStructure,
            namingRules: .chronoframeDefault,
            sourceFolders: previewReviewStore.sourceFolders
        )
    }

    /// Loads the Review tab from the finished run. The source and folder structure
    /// come from that run's preflight, never from Setup, so a watched-source or
    /// Photos import (which plans from its own folder) previews the same
    /// destination folders the real plan will use (INV-36).
    func loadPreviewReviewForCurrentRun() async {
        let preflight = runSessionStore.lastPreflight
        await previewReviewStore.load(
            artifactPath: runSessionStore.summary?.artifacts.previewReviewPath,
            destinationRoot: runSessionStore.summary?.artifacts.destinationRoot,
            sourceRoot: preflight?.resolvedSourcePath,
            folderStructure: preflight?.configuration.folderStructure,
            sourceFolders: runSessionStore.requestedSourceFolders
        )
    }

    /// Opens read access to the source the loaded preview was planned from, so
    /// the sheet can read the metadata that pairs RAW+JPEG and Live Photos. Only
    /// a bookmark that covers that folder will do: Setup may have been pointed
    /// somewhere else since the preview, and its bookmark opens nothing useful.
    /// A Photos import's staging folder is in the app's container and needs
    /// none, and neither does a folder the app can already read. When no access
    /// can be had the sheet is blocked rather than computing without pairs.
    /// Several chosen folders are each opened; their staging folder says nothing
    /// about them.
    func batchClockSourceAccess() async -> BatchClockSheetModel.SourceAccess {
        if let context = runCoordinator.activeWatchedImportContext {
            return await batchClockAccess(to: [context.sourceURL.path], watchedBookmark: context.sourceBookmark)
        }
        if runCoordinator.activePhotosImportContext != nil {
            return .notNeeded
        }
        let chosen = previewReviewStore.sourceFolders
        if !chosen.isEmpty {
            return await batchClockAccess(to: chosen)
        }
        let root = (previewReviewStore.sourceRoot ?? setupStore.sourcePath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !root.isEmpty else { return .notNeeded }
        return await batchClockAccess(to: [root])
    }

    /// Access to every folder (or loose file) behind the preview. One the
    /// session already holds is not started again; the others are opened with
    /// the bookmarks that cover them. Each must then open, or the sheet is
    /// blocked: pairs in a folder that can't be read are missed without a word
    /// (chronoframe-planning#138). The disk is asked off the main actor and only
    /// for so long, and nothing is mounted (#127).
    private func batchClockAccess(
        to folders: [String], watchedBookmark: FolderBookmark? = nil
    ) async -> BatchClockSheetModel.SourceAccess {
        let saved = watchedBookmark == nil ? activeSourceBookmarkKeys().compactMap { preferencesStore.bookmark(for: $0) } : []
        // Held from here, so a change to the list meanwhile can't close it.
        let session = watchedBookmark == nil ? bookmarkPathResolver.sessionAccess : nil
        var held: SecurityScopedFolderAccess?
        var needed: [FolderBookmark] = watchedBookmark.map { [$0] } ?? []
        var toOpen: [String] = []
        for folder in folders {
            // No answer: the folder must not be touched here either.
            guard let isOpen = await batchClockCanOpen(folder) else { return .unavailable }
            if isOpen, let session, session.paths.contains(where: { Self.savedPath(folder, isInsideOrEqualTo: $0) }) {
                held = session.access
                continue
            }
            toOpen.append(folder)
            for bookmark in saved
            where Self.savedPath(folder, isInsideOrEqualTo: bookmark.path) && !needed.contains(bookmark) {
                needed.append(bookmark)
            }
        }
        let opened: SecurityScopedFolderAccess?
        if needed.isEmpty {
            opened = nil
        } else {
            let result = await SourcePresenceCheck.answer(within: sourceProbeTimeout) { [folderAccessService, needed] in
                await folderAccessService.openWithoutMounting(needed)
            }
            guard let result else { return .unavailable }
            // A stale bookmark can start no scope at all. Only an independent
            // successful read below can then allow the correction.
            opened = result.startedKeys.isEmpty ? nil : result.access
        }
        for folder in toOpen {
            guard await batchClockCanOpen(folder) == true else {
                opened?.close()
                return .unavailable
            }
        }
        guard held != nil || opened != nil else { return .notNeeded }
        return .opened(SecurityScopedFolderAccess(onClose: { _ in
            opened?.close()
            // Held until here: a change to the list replaces the session's access.
            held = nil
        }))
    }

    /// nil when the folder doesn't answer within `sourceProbeTimeout`.
    private func batchClockCanOpen(_ path: String) async -> Bool? {
        let probe = batchClockFolderProbe
        return await SourcePresenceCheck.answer(within: sourceProbeTimeout) { await probe(path) }
    }

    /// By the saved strings alone, so no disk is touched: chosen folders and
    /// their bookmarks are both saved with links resolved.
    private static func savedPath(_ path: String, isInsideOrEqualTo folder: String) -> Bool {
        path == folder || path.hasPrefix(folder == "/" ? "/" : folder + "/")
    }

    /// True while a watched-source Review & Import flow is in flight;
    /// the toolbar Transfer button stays enabled from the import context
    /// even when Setup paths are empty.
    var hasActiveWatchedImport: Bool {
        runCoordinator.activeWatchedImportContext != nil
    }

    /// True while an Apple Photos Review & Import flow is in flight; keeps the
    /// Transfer button enabled from the pinned context even with empty Setup.
    var hasActivePhotosImport: Bool {
        runCoordinator.activePhotosImportContext != nil
    }

    /// Edited-version counts of the Photos import the current or last run
    /// belongs to; nil for every other run.
    var photosImportEditedVersionCounts: PhotosImportEditedVersionCounts? {
        runCoordinator.photosImportEditedVersionCounts
    }

    /// Single navigation entry point. Setting both sidebar selection and the
    /// nested Organize sub-section in one place keeps the two-axis routing
    /// consistent across coordinators and views.
    func navigate(to route: AppRoute) {
        selection = route.sidebar
        if let sub = route.organizeSubSection {
            organizeSubSelection = sub
        }
    }

    func dismissTransientError() {
        transientErrorMessage = nil
    }

    func chooseSourceFolder() async {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        await setupCoordinator.chooseSourceFolder()
    }

    /// Opens the picker at `directory` (nil: the default start) and, when a folder is chosen, makes it the one source folder. True when chosen.
    @discardableResult
    func chooseSourceFolder(openingAt directory: URL?) async -> Bool {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return false }
        return await setupCoordinator.chooseSourceFolder(openingAt: directory)
    }

    func addSourceItems(_ urls: [URL]) async {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        await setupCoordinator.addSourceItems(urls)
    }

    func removeSourceItem(_ url: URL) async {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        await setupCoordinator.removeSourceItem(url)
    }

    func removeUnreachableSource(_ folder: UnreachableSourceFolder) async {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        await setupCoordinator.removeUnreachableSource(atPath: folder.path)
    }

    /// Looks again at the listed folders after a drive appears or goes, or the
    /// app comes back from Finder. A pending import keeps its preview.
    func recheckSourceReachability() async {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling,
              !hasActiveWatchedImport, !hasActivePhotosImport else { return }
        await setupCoordinator.recheckSourceReachability { [weak self] in
            guard let self else { return false }
            // An import may have started while the disk was answering.
            return !self.hasActiveWatchedImport && !self.hasActivePhotosImport
        }
    }

    /// Whether the camera-clock sheet can open a chosen folder; tests replace it.
    var batchClockFolderProbe: @Sendable (String) async -> Bool = { path in
        await SourcePresenceCheck.shared.canOpen(path)
    }

    /// How the recheck asks which folders are on disk; tests replace it.
    var sourcePresenceProbe: @Sendable (String) async -> Bool {
        get { setupCoordinator.sourcePresenceProbe }
        set { setupCoordinator.sourcePresenceProbe = newValue }
    }

    var sourceProbeTimeout: Duration {
        get { setupCoordinator.sourceProbeTimeout }
        set { setupCoordinator.sourceProbeTimeout = newValue }
    }

    func selectSourceFolder(_ url: URL) async {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        await setupCoordinator.selectSourceFolder(url)
    }

    func selectDestinationFolder(_ url: URL) async {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        await setupCoordinator.selectDestinationFolder(url)
    }

    /// Handles files/folders dragged onto the app. Single-folder drops
    /// are used directly; file drops and multi-item drops get staged into
    /// a symlink directory so the existing pipeline can walk them. Falls
    /// back to `transientErrorMessage` on failure.
    func applyDrop(urls: [URL]) async {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        await setupCoordinator.applyDrop(urls: urls)
    }

    func chooseDestinationFolder() async {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        await setupCoordinator.chooseDestinationFolder()
    }

    func useProfile(named name: String) {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        setupCoordinator.useProfile(named: name)
    }

    func clearSelectedProfile() {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        setupCoordinator.clearSelectedProfile()
    }

    func refreshProfiles() {
        setupCoordinator.refreshProfiles()
    }

    func saveCurrentPathsAsProfile() {
        setupCoordinator.saveCurrentPathsAsProfile()
    }

    func overwriteProfile(named name: String) {
        setupCoordinator.overwriteProfile(named: name)
    }

    func deleteProfile(named name: String) {
        setupCoordinator.deleteProfile(named: name)
    }

    /// A rebuild belongs to the import on screen. Only a request for Setup's
    /// folders may replace that import and retire its staging directory.
    func startPreview(fromSetup: Bool = false) async {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling, !saysStillChecking() else { return }
        guard !isStartingRun, !photosImportStore.isPreparingImport else { return }
        guard !fromSetup || canStartSetupRun else { return }
        // Finding #7: organize and deduplicate mutate the same destination, so
        // they must never run concurrently. Reject an organize run while a
        // deduplicate scan/commit is in flight.
        guard !deduplicateSessionStore.isWorking else {
            transientErrorMessage = String(localized: "Finish the duplicate cleanup before organizing.", bundle: .module)
            return
        }
        isStartingRun = true
        defer { isStartingRun = false }
        let watched = runCoordinator.activeWatchedImportContext
        let photos = runCoordinator.activePhotosImportContext
        if fromSetup || (watched == nil && photos == nil) {
            guard await sourceFoldersAllowARun() else { return }
        }
        // The checks can wait on a slow share. Never replace an import that
        // arrived during that wait or resurrect one discarded by a Setup edit.
        guard watched == runCoordinator.activeWatchedImportContext,
              photos == runCoordinator.activePhotosImportContext else { return }
        await previewReviewStore.resetAfterPendingWrites()
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling,
              watched == runCoordinator.activeWatchedImportContext,
              photos == runCoordinator.activePhotosImportContext else { return }
        guard !deduplicateSessionStore.isWorking else {
            transientErrorMessage = String(localized: "Finish the duplicate cleanup before organizing.", bundle: .module)
            return
        }
        if !fromSetup, let watched {
            await runCoordinator.startPreview(importContext: watched)
        } else if !fromSetup, let photos {
            await runCoordinator.startPreview(
                photosImportContext: photos, editedVersionCounts: runCoordinator.photosImportEditedVersionCounts
            )
        } else {
            await runCoordinator.startPreview()
        }
    }

    /// The one gate before Setup's folders are previewed or copied: looks at
    /// them again, so a drive unplugged since launch is not left out quietly,
    /// and says why when one blocks.
    private func sourceFoldersAllowARun() async -> Bool {
        setupStore.setCheckingSourceFolders(true)
        await setupCoordinator.recheckSourceReachability()
        setupStore.setCheckingSourceFolders(false)
        if let message = unreachableSourceMessage {
            transientErrorMessage = message
            return false
        }
        return true
    }

    /// A click while a start is still waiting on the disk is answered, not ignored.
    private func saysStillChecking() -> Bool {
        guard setupStore.isCheckingSourceFolders else { return false }
        transientErrorMessage = String(localized: "Chronoframe is still checking your folders.", bundle: .module)
        return true
    }

    /// What stops a copy from starting now, saying why when there is something to say.
    private func canCopyNow() -> Bool {
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return false }
        guard !deduplicateSessionStore.isWorking else {
            transientErrorMessage = String(localized: "Finish the duplicate cleanup before organizing.", bundle: .module)
            return false
        }
        if previewReviewStore.isStale || previewReviewStore.hasPendingWrites {
            transientErrorMessage = String(localized: "Rebuild the preview before copying so Chronoframe copies exactly the corrected plan.", bundle: .module)
            return false
        }
        return true
    }

    func startTransfer() async {
        await startCopy(batch: nil)
    }

    /// What a copy would read and write right now, and the preview it follows.
    private struct CopyInputs: Equatable {
        let configuration: RunConfiguration
        let sourceItems: [URL]
        let previewStatus: RunStatus
        let isImportPending: Bool
    }

    private func copyInputs() -> CopyInputs {
        CopyInputs(
            configuration: setupStore.makeConfiguration(preferences: preferencesStore, mode: .transfer),
            sourceItems: setupStore.sourceItems,
            previewStatus: runSessionStore.status,
            isImportPending: hasActiveWatchedImport || hasActivePhotosImport
        )
    }

    /// Every copy, whole or a free part, starts here.
    private func startCopy(batch: FreeTestBatchSelection?) async {
        guard !saysStillChecking(), !isStartingRun, canCopyNow() else { return }
        if !hasActiveWatchedImport, !hasActivePhotosImport {
            isStartingRun = true
            defer { isStartingRun = false }
            let asked = copyInputs()
            guard await sourceFoldersAllowARun(), canCopyNow() else { return }
            // The folders, destination or profile may have changed during the
            // wait; only what was previewed is copied.
            guard copyInputs() == asked else {
                transientErrorMessage = String(localized: "Your folders or settings changed while Chronoframe was checking them. Preview again before copying.", bundle: .module)
                return
            }
        }
        await runCoordinator.startTransfer(batch: batch)
    }

    /// Watches Settings and Setup changes so a finished preview never stays
    /// fresh under modified inputs (CF-30):
    /// - Settings layout or Smart Events changes mark the preview stale (keeping
    ///   it visible with Rebuild Preview promoted and Start Copying disabled).
    /// - Setup source, destination, source-list, or profile changes reset the
    ///   finished preview back to `.idle`.
    private func observePreviewInvalidation() {
        let markStaleIfPreviewReady: @MainActor () -> Void = { [weak self] in
            guard let self, self.runSessionStore.status == .dryRunFinished else { return }
            self.previewReviewStore.markStale()
        }
        preferencesStore.$folderStructure
            .removeDuplicates()
            .dropFirst()
            .sink { _ in markStaleIfPreviewReady() }
            .store(in: &previewInvalidationObservers)
        preferencesStore.$smartEventSuggestionsEnabled
            .removeDuplicates()
            .dropFirst()
            .sink { _ in markStaleIfPreviewReady() }
            .store(in: &previewInvalidationObservers)

        let resetPreviewIfReady: @MainActor () -> Void = { [weak self] in
            guard let self, !self.runSessionStore.isRunning, !self.runSessionStore.isCancelling else { return }
            // Only actual changes arrive here. Cancelling a picker must not
            // discard a staged export, nor may a later copy use the old source.
            self.runCoordinator.invalidatePhotosImportContext()
            self.runCoordinator.invalidateWatchedImportContext()
            guard self.runSessionStore.status == .dryRunFinished else { return }
            self.runSessionStore.invalidateFinishedPreview()
            self.previewReviewStore.reset()
        }
        setupStore.$sourcePath
            .removeDuplicates()
            .dropFirst()
            .sink { _ in resetPreviewIfReady() }
            .store(in: &previewInvalidationObservers)
        setupStore.$destinationPath
            .removeDuplicates()
            .dropFirst()
            .sink { _ in resetPreviewIfReady() }
            .store(in: &previewInvalidationObservers)
        setupStore.$sourceItems
            .removeDuplicates()
            .dropFirst()
            .sink { _ in resetPreviewIfReady() }
            .store(in: &previewInvalidationObservers)
        setupStore.$selectedProfileName
            .removeDuplicates()
            .dropFirst()
            .sink { _ in resetPreviewIfReady() }
            .store(in: &previewInvalidationObservers)
    }

    func confirmRunPrompt() {
        runCoordinator.confirmRunPrompt()
    }

    func confirmRunPromptStartFresh() {
        runCoordinator.confirmRunPromptStartFresh()
    }

    func dismissRunPrompt() {
        runCoordinator.dismissRunPrompt()
    }

    /// Recompute the trial status shown in Settings (free-trial step 5, T14).
    ///
    /// `TrialStatusStore` shipped dark in T6 with nothing calling `refresh`, so
    /// it held `.loading` forever. The License tab is its first reader, which
    /// makes wiring this its job — without it the tab would show "Checking your
    /// purchase…" permanently.
    func refreshTrialStatus() async {
        let snapshot = await trialEntitlementResolver()
        trialStatusStore.refresh(entitlement: snapshot.state, accountKey: snapshot.accountKey)
    }

    // MARK: - Unlock (free-trial step 5, T13)

    /// Non-nil while a refused operation is waiting on an unlock decision.
    ///
    /// Reads both stores. Organize/reorganize refusals land in
    /// `RunSessionStore`; a refused duplicate cleanup lands in
    /// `DeduplicateSessionStore`, which is a separate store with its own
    /// status. Checking only the first would leave a customer who exhausted
    /// the dedupe allowance looking at an error with no way to unlock.
    var unlockRefusal: TrialAuthorizationRefusal? {
        runSessionStore.lastRefusal ?? deduplicateSessionStore.lastRefusal ?? requestedUnlockRefusal
    }

    /// An unlock the person asked for from the preview (Unlock to Copy
    /// Everything), as opposed to one an operation was refused for. Nothing was
    /// refused, so no store holds it; it lives here until the sheet closes.
    @Published private(set) var requestedUnlockRefusal: TrialAuthorizationRefusal?

    /// The requested unlock came from the finished-copy card, which has no Start
    /// Copying button to press once the person has unlocked.
    private var requestedUnlockCameFromFinishedRun = false

    /// True when the open unlock sheet is one the person asked for, not one an
    /// operation was refused for, so its copy must not describe a refused run.
    var unlockWasRequested: Bool {
        runSessionStore.lastRefusal == nil
            && deduplicateSessionStore.lastRefusal == nil
            && requestedUnlockRefusal != nil
    }

    /// Free organize copies left, for the preview and the actions it offers; nil
    /// when the allowance does not apply or is not known (FRX C-07).
    var organizeAllowanceRemaining: Int? {
        TrialRemaining.value(
            status: trialStatusStore.status,
            meter: .organize,
            isAppStoreChannel: isAppStoreChannel
        )
    }

    /// Ask the engine to propose a free copy of that month. Copies nothing: the
    /// sheet that follows lists the files, and only its button copies them (C-06).
    func startFreeMonthCopy(_ option: FreeMonthOption) async {
        guard let remaining = organizeAllowanceRemaining, remaining > 0 else { return }
        let request = FreeMonthRequest(key: option.key, limit: remaining)
        await startCopy(batch: FreeTestBatchSelection(requestingMonth: request))
    }

    /// Open the unlock sheet for the plan on screen, without starting anything.
    /// `fromFinishedRun` marks the card after a free copy, where unlocking has to
    /// lead to a fresh preview of what is left (see `retryAfterUnlock`).
    func requestUnlockForPlan(requested: Int? = nil, fromFinishedRun: Bool = false) {
        guard let remaining = organizeAllowanceRemaining else { return }
        requestedUnlockCameFromFinishedRun = fromFinishedRun
        requestedUnlockRefusal = .allowanceSpent(
            TrialRefusal(
                meter: .organize,
                requested: requested ?? runSessionStore.metrics.plannedCount,
                remaining: remaining
            )
        )
    }

    /// Open the unlock sheet for the reviewed duplicate groups on screen, without
    /// removing anything (FRX C-13). Nothing was refused, so no store holds it.
    func requestUnlockForDuplicates(requested: Int, remaining: Int) {
        requestedUnlockRefusal = .allowanceSpent(
            TrialRefusal(meter: .dedupe, requested: requested, remaining: remaining)
        )
    }

    /// The free removal batch the sheet can offer: only for a spent dedupe allowance
    /// that still has something left, and only when the reviewed plan is larger than
    /// what is left (FRX C-13).
    var offeredFreeDedupeBatch: FreeDedupeBatch? {
        guard case let .allowanceSpent(details)? = unlockRefusal,
              details.meter == .dedupe,
              details.remaining > 0 else { return nil }
        return deduplicateSessionStore.freeBatchOffer(remaining: details.remaining)
    }

    /// The person chose the free removal in the sheet. Closes the sheet and asks the
    /// review screen to open its confirmation dialog; nothing is moved to the Trash
    /// until that dialog is confirmed.
    func runOfferedFreeDedupeBatch() {
        guard offeredFreeDedupeBatch != nil else { return }
        deduplicateSessionStore.dismissRefusal()
        requestedUnlockRefusal = nil
        // A refused commit paused the review, and the dialog lives on the
        // review footer. Does nothing when the review is already on screen.
        resumePausedDeduplicateReview()
        deduplicateSessionStore.wantsFreeBatchConfirmation = true
    }

    /// A smaller run the remaining allowance covers, when one was offered
    /// alongside the refusal (free-trial step 5, T15).
    ///
    /// Only organize refuses with a plan in hand, so only `RunSessionStore`
    /// ever has one.
    var offeredFreeTestBatch: FreeTestBatch? {
        runSessionStore.lastOfferedBatch
    }

    /// Run the batch the sheet just displayed.
    ///
    /// Like `retryAfterUnlock`, this restarts from preflight rather than
    /// reusing the refused run's plan. What pins the outcome to what the
    /// customer saw is the selection, not the plan: it names each file and the
    /// content it had when the sheet listed it, so the re-plan can only ever
    /// copy a subset of that list.
    func runOfferedFreeTestBatch() async {
        guard let batch = runSessionStore.lastOfferedBatch, !batch.included.isEmpty else { return }
        let selection = batch.selection
        runSessionStore.dismissRefusal()
        await startCopy(batch: selection)
    }

    /// The customer closed the sheet without unlocking. Nothing to clean up:
    /// both stores released everything they held when they refused, because
    /// neither operation started.
    func dismissUnlockSheet() {
        runSessionStore.dismissRefusal()
        deduplicateSessionStore.dismissRefusal()
        requestedUnlockRefusal = nil
        requestedUnlockCameFromFinishedRun = false
    }

    /// Start over after an unlock, from preflight.
    ///
    /// The prepared run and its plan are deliberately NOT reused. They were
    /// built before the purchase and the source folder may have changed since;
    /// confirming a stale plan would copy something the customer never saw.
    /// `startTransfer`/`startPreview` rebuild the configuration from Setup and
    /// re-run preflight and planning from scratch.
    ///
    /// Reorganize is not retried automatically: rebuilding its request needs a
    /// target structure that lives in the view that started it, and inventing
    /// one would be a guess. That sheet just closes and the customer re-invokes
    /// the action, which is one click and cannot be wrong.
    func retryAfterUnlock() async {
        // The callback may already be queued when License settings or the
        // customer dismisses the refusal. currentMode outlives that refusal
        // and must not by itself authorize starting another operation.
        guard unlockRefusal != nil else { return }

        // A requested unlock started no operation, so there is nothing to
        // retry: from a preview the person presses Start Copying, now shown again.
        let wasRequestedFromFinishedRun = requestedUnlockCameFromFinishedRun
        requestedUnlockCameFromFinishedRun = false
        requestedUnlockRefusal = nil

        // The finished-copy card has no Start Copying, and its unlock button is
        // gone now, so lead to a fresh preview of what is left, from where that
        // copy came: a Watched Sources import goes back to its source, a Photos
        // import back to Photos, and a Setup run only while Setup still points at
        // the same folders. Copying stays the person's next click; a re-plan also
        // sees the files copied a moment ago.
        if wasRequestedFromFinishedRun,
           runSessionStore.lastRefusal == nil,
           deduplicateSessionStore.lastRefusal == nil {
            guard !isStartingRun, !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
            guard !deduplicateSessionStore.isWorking else {
                transientErrorMessage = String(localized: "Finish the duplicate cleanup before organizing.", bundle: .module)
                return
            }
            isStartingRun = true
            defer { isStartingRun = false }
            if case .setup = runCoordinator.lastTransferOrigin {
                guard await sourceFoldersAllowARun() else { return }
                // The check can wait on a slow share; a cleanup may have started.
                guard !deduplicateSessionStore.isWorking else {
                    transientErrorMessage = String(localized: "Finish the duplicate cleanup before organizing.", bundle: .module)
                    return
                }
            }
            await previewReviewStore.resetAfterPendingWrites()
            guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
            await runCoordinator.startPreviewOfLastTransferSource()
            return
        }

        // The sheet shows the Organize refusal ahead of the Deduplicate one
        // (see `unlockRefusal`), so that is the one the customer just unlocked.
        // Act on it first.
        //
        // A dedupe refusal leaves its reviewed clusters paused and intact, so
        // there is nothing to rebuild and nothing safe to auto-run: committing
        // on the customer's behalf the moment a purchase completes would remove
        // files without them asking twice. Closing the sheet returns them to
        // their paused review, one click from Clean Up.
        if runSessionStore.lastRefusal == nil {
            deduplicateSessionStore.dismissRefusal()
            return
        }

        // Unlocking covers both operations, so a Deduplicate refusal sitting
        // behind the Organize one is stale. Clear it or the sheet reopens for
        // an unlocked customer once the Organize refusal is gone.
        deduplicateSessionStore.dismissRefusal()
        let refusedMode = runSessionStore.currentMode
        runSessionStore.dismissRefusal()
        switch refusedMode {
        case .transfer:
            await startTransfer()
        case .preview:
            await startPreview()
        default:
            break
        }
    }

    func cancelRun() {
        switch selection {
        case .organize:
            runCoordinator.cancelRun()
        case .photos:
            runCoordinator.cancelRun()
        case .deduplicate:
            deduplicateSessionStore.cancel()
        case .verify:
            verifyStore.cancel()
        case .guardian:
            guardianStore.cancelScan()
        case .profiles:
            runCoordinator.cancelRun()
        case .nasLibrary:
            nasWorkspaceStore.stop()
        }
    }

    func cancelOrganizeRun() {
        runCoordinator.cancelRun()
    }

    func cancelDeduplicateRun() {
        deduplicateSessionStore.cancel()
    }

    /// Where dedupe scans run. A folder chosen from Deduplicate wins; until
    /// then, the app falls back to the active organized destination.
    var deduplicateDestinationPath: String {
        if !preferencesStore.lastDeduplicateDestinationPath.isEmpty {
            return preferencesStore.lastDeduplicateDestinationPath
        }
        if !setupStore.destinationPath.isEmpty {
            return setupStore.destinationPath
        }
        return historyStore.destinationRoot
    }

    /// The folder whose protected-folder list is in force: the folder of the scan or review the
    /// session holds, else the current Deduplicate folder. Reading, showing, editing and applying
    /// the list all use this one folder, so another folder's list never reaches a review (INV-35).
    var deduplicateFolderRulesRootPath: String {
        (deduplicateSessionStore.activeScanDestinationPath ?? deduplicateDestinationPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasDedicatedDeduplicateDestinationPath: Bool {
        !preferencesStore.lastDeduplicateDestinationPath.isEmpty
    }

    var deduplicateDestinationHelper: String {
        if hasDedicatedDeduplicateDestinationPath {
            return String(localized: "Only this folder is scanned for duplicates.", bundle: .module)
        }
        if deduplicateDestinationPath.isEmpty {
            return String(localized: "Choose the folder to scan for duplicate photos.", bundle: .module)
        }
        return String(localized: "Using the Organize destination until you choose a Deduplicate folder.", bundle: .module)
    }

    func chooseDeduplicateDestinationFolder() async {
        guard let url = folderAccessService.chooseFolder(
            startingAt: deduplicateDestinationPath,
            prompt: "Choose Deduplicate Folder"
        ) else {
            return
        }

        adoptDeduplicateFolder(url)
    }

    private func adoptDeduplicateFolder(_ url: URL) {
        do {
            try folderAccessService.validateFolder(url, role: .destination)
        } catch {
            transientErrorMessage = UserFacingErrorMessage.message(for: error, context: .setup)
            return
        }

        if let refusal = NASDeduplicateFolderRefusal.refusal(for: url, classifier: volumeClassifier) {
            transientErrorMessage = UserFacingErrorMessage.message(for: refusal, context: .setup)
            return
        }

        // Persist the bookmark BEFORE the path so the two never drift. If
        // bookmark creation fails (e.g. APFS volume not bookmarkable, sandbox
        // mismatch), surface the error and leave the destination unchanged
        // — the previously-chosen folder, if any, stays valid.
        do {
            let bookmark = try folderAccessService.makeBookmark(for: url, key: Self.deduplicateDestinationBookmarkKey)
            preferencesStore.storeBookmark(bookmark)
            preferencesStore.lastDeduplicateDestinationPath = url.path
            let recents = deduplicateSessionStore.runHistory.map { DeduplicateRecentFolderBookmarks.key(for: $0.folderPath) }
            if recents.contains(DeduplicateRecentFolderBookmarks.key(for: url.path)) {
                recentDeduplicateBookmarks.store(bookmark, forFolder: url.path)
            }
            deduplicateSessionStore.resetIfDestinationChanged(to: url.path)
            refreshDeduplicateFolderRules()
        } catch {
            transientErrorMessage = UserFacingErrorMessage.message(for: error, context: .setup)
        }
    }

    /// Drop the dedicated Deduplicate folder and any bookmark backing it.
    /// `deduplicateDestinationPath` then falls back to the active Organize
    /// destination (or the most recently used history root) on next access.
    func clearDeduplicateDestinationFolder() {
        preferencesStore.removeBookmark(for: Self.deduplicateDestinationBookmarkKey)
        preferencesStore.lastDeduplicateDestinationPath = ""
        deduplicateSessionStore.resetIfDestinationChanged(to: deduplicateDestinationPath)
        refreshDeduplicateFolderRules()
    }

    func useDeduplicateHistoryFolder(_ record: DeduplicateFolderHistoryRecord) {
        let path = record.folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }

        var url = URL(fileURLWithPath: path, isDirectory: true)
        let scope: SecurityScopedFolderAccess?
        switch recentDeduplicateBookmarks.resolve(folderPath: path) {
        case let .folder(resolved, bookmark):
            url = resolved
            scope = folderAccessService.scopedAccess(for: [bookmark])
        case .inTrash:
            transientErrorMessage = UnreachableSourceText.trashedMessage(path: path, isListed: false)
            return
        case .unavailable:
            // Access the app may already hold, such as for a folder inside the Organize destination.
            scope = destinationSecurityScope(destinationRoot: path)
        }
        defer { scope?.close() }

        do {
            try folderAccessService.validateFolder(url, role: .destination)
        } catch {
            if DeduplicateRecentFolderBookmarks.folderIsMissing(url.path) {
                transientErrorMessage = String(localized: "That Deduplicate folder is no longer available. Choose it again to continue.", bundle: .module)
            } else if let validationError = error as? FolderValidationError {
                switch validationError {
                case .notDirectory:
                    transientErrorMessage = UserFacingErrorMessage.message(for: validationError, context: .setup)
                case .unwritable where scope != nil:
                    transientErrorMessage = UserFacingErrorMessage.message(for: validationError, context: .setup)
                default:
                    chooseDeduplicateFolderAgain(url)
                }
            } else {
                chooseDeduplicateFolderAgain(url)
            }
            return
        }

        if let refusal = NASDeduplicateFolderRefusal.refusal(for: url, classifier: volumeClassifier) {
            transientErrorMessage = UserFacingErrorMessage.message(for: refusal, context: .setup)
            return
        }

        do {
            let bookmark = try folderAccessService.makeBookmark(for: url, key: Self.deduplicateDestinationBookmarkKey)
            preferencesStore.storeBookmark(bookmark)
            preferencesStore.lastDeduplicateDestinationPath = url.path
            // The bookmark follows its folder, so the row can name a path the folder has left.
            let wasMoved = !DeduplicateRecentFolderBookmarks.isSameLocation(path, url.path)
            if wasMoved {
                recentDeduplicateBookmarks.forget(folderPath: path)
                deduplicateSessionStore.moveRunHistoryFolder(from: record.folderPath, to: url.path)
            }
            recentDeduplicateBookmarks.store(bookmark, forFolder: wasMoved ? url.path : path)
            resetDeduplicate()
            refreshDeduplicateFolderRules()
            if wasMoved {
                transientErrorMessage = FollowedFolder(from: path, to: url.path).message
            }
        } catch {
            transientErrorMessage = UserFacingErrorMessage.message(for: error, context: .setup)
        }
    }

    /// The folder is there but the app has no permission for it: only the panel can grant it.
    private func chooseDeduplicateFolderAgain(_ folder: URL) {
        guard let url = folderAccessService.chooseFolder(
            openingAt: folder,
            prompt: "Choose Deduplicate Folder",
            message: AppLocalization.format("Choose “%@” again to let Chronoframe open it.", folder.lastPathComponent)
        ) else { return }
        adoptDeduplicateFolder(url)
    }

    /// Open Finder with the active Deduplicate destination selected. Only
    /// meaningful when `hasDedicatedDeduplicateDestinationPath` is true —
    /// the Organize destination already has its own reveal in Setup.
    func revealDeduplicateDestinationInFinder() {
        let path = deduplicateDestinationPath
        guard !path.isEmpty else { return }
        finderService.revealInFinder(path)
    }

    func openDeduplicateRunHistory() async {
        let destination = deduplicateDestinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !destination.isEmpty else {
            transientErrorMessage = String(localized: "Choose a Deduplicate folder before opening its run history.", bundle: .module)
            return
        }

        navigate(to: .organize(.history))
        let scope = deduplicateSecurityScope(destination: destination)
        await historyStore.refresh(destinationRoot: destination)
        scope?.close()
    }

    func startDeduplicateScan() {
        // Finding #7: don't scan for duplicates while an organize run (including
        // its preflight) is mutating or about to mutate the destination.
        guard !runSessionStore.isRunning else {
            transientErrorMessage = String(localized: "Finish the current organize run before scanning for duplicates.", bundle: .module)
            return
        }
        let destination = deduplicateDestinationPath
        guard !destination.isEmpty else {
            transientErrorMessage = String(localized: "Choose a destination folder before running a deduplicate scan.", bundle: .module)
            return
        }
        if let refusal = NASDeduplicateFolderRefusal.refusal(
            for: URL(fileURLWithPath: destination, isDirectory: true),
            classifier: volumeClassifier
        ) {
            transientErrorMessage = UserFacingErrorMessage.message(for: refusal, context: .setup)
            return
        }
        // A scan or paused review still held for another folder would make the list read below
        // count as "another folder's" and be ignored (INV-35); the new scan replaces it anyway.
        deduplicateSessionStore.resetIfDestinationChanged(to: destination)
        // The list is read again here, so the scan carries the protection as it is now.
        refreshDeduplicateFolderRules()
        let configuration = preferencesStore.makeDeduplicateConfiguration(
            destinationPath: destination,
            folderRules: deduplicateFolderRules
        )
        deduplicateSessionStore.startScan(
            configuration: configuration,
            folderRules: deduplicateFolderRules,
            securityScope: deduplicateSecurityScope(destination: destination)
        )
    }

    func commitDeduplicateDecisions() {
        guard !runSessionStore.isRunning else {
            transientErrorMessage = String(localized: "Finish the current organize run before deleting duplicates.", bundle: .module)
            return
        }
        // Always resolve protection and security scope against the folder that
        // was actually scanned for this review (INV-35).
        let destination = (deduplicateSessionStore.activeScanDestinationPath ?? deduplicateDestinationPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !destination.isEmpty else { return }
        // Read the list again before anything is trashed. A prepared plan survives when the list
        // did not change; a change discards it (the store does that) and the plan is rebuilt.
        let resolvedRules: ResolvedDeduplicateFolderRules
        if destination == deduplicateDestinationPath.trimmingCharacters(in: .whitespacesAndNewlines) {
            refreshDeduplicateFolderRulesIfChanged()
            resolvedRules = deduplicateFolderRules
        } else {
            let resolved = resolveDeduplicateFolderRules(forRoot: destination)
            let currentProblems = deduplicateSessionStore.protectionBlock?.problems ?? []
            if resolved.protectedFolders != deduplicateSessionStore.currentAppliedProtectedFolders
                || resolved.problems != currentProblems
            {
                deduplicateSessionStore.applyFolderRules(resolved, forRoot: destination)
            }
            resolvedRules = resolved
        }
        // A missing, unchecked or unreadable list pauses removal until the person fixes it.
        guard deduplicateSessionStore.protectionBlock == nil else { return }
        let configuration = preferencesStore.makeDeduplicateConfiguration(
            destinationPath: destination,
            folderRules: resolvedRules
        )
        // Commit only clusters the user has reviewed/approved. The full-plan
        // path would also trash scan-time preselects in unreviewed
        // low/medium-confidence clusters (incl. dHash-only weak matches),
        // violating the review-only invariant and deleting more files than
        // the confirmation dialog (which shows the reviewed count) states.
        let started = deduplicateSessionStore.commitReviewed(
            configuration: configuration,
            securityScope: deduplicateSecurityScope(destination: destination)
        )
        // Nothing was removed and the review is kept. Either the list changed after the person
        // confirmed a plan (they look at what will be removed now and confirm again), or the engine
        // refused a plan that named a protected file (its own message says nothing was moved).
        if !started, deduplicateSessionStore.protectionBlock == nil {
            transientErrorMessage = deduplicateSessionStore.confirmedPlanWasInvalidated
                ? ProtectedFoldersCopy.changedBeforeCleanUp
                : (deduplicateSessionStore.lastErrorMessage ?? ProtectedFoldersCopy.changedBeforeCleanUp)
        }
    }

    func resetDeduplicate() {
        deduplicateSessionStore.reset()
    }

    func resumePausedDeduplicateReview() {
        guard deduplicateSessionStore.hasPausedReview else { return }
        let destination = (deduplicateSessionStore.activeScanDestinationPath ?? deduplicateDestinationPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = destination.isEmpty ? nil : deduplicateSecurityScope(destination: destination)
        deduplicateSessionStore.resumePausedReview(securityScope: scope)
    }

    // MARK: - Protected folders (C-08)

    /// Reads the list for the current Deduplicate folder, publishes it and hands it to the session
    /// store, which applies it to the review in front of the person without a rescan.
    func refreshDeduplicateFolderRules() {
        loadDeduplicateFolderRules(alwaysApply: true)
    }

    /// For moments when nothing the person did changed the list (the app coming to the front, the
    /// start of a commit): the store is only told when what was read differs from what it was given,
    /// so a plan frozen for the confirmation dialog is not thrown away for nothing.
    private func refreshDeduplicateFolderRulesIfChanged(mounting: BookmarkMounting = .allowed) {
        loadDeduplicateFolderRules(alwaysApply: false, mounting: mounting)
    }

    private func resolveDeduplicateFolderRules(
        forRoot root: String,
        mounting: BookmarkMounting = .allowed
    ) -> ResolvedDeduplicateFolderRules {
        let trimmed = root.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ResolvedDeduplicateFolderRules(protectedFolders: [], preferredFolders: [], problems: [])
        }
        // The resolver checks each protected folder on disk. In the sandbox that check fails
        // without the folder's bookmark scope and would read as "unavailable", pausing removal.
        let scope = deduplicateSecurityScope(destination: trimmed, mounting: mounting)
        defer { scope?.close() }
        return DeduplicateFolderRulesResolver.resolve(
            deduplicateFolderRulesStore.load(folderPath: trimmed),
            root: trimmed
        )
    }

    private func loadDeduplicateFolderRules(
        alwaysApply: Bool,
        rootOverride: String? = nil,
        mounting: BookmarkMounting = .allowed
    ) {
        let root = (rootOverride ?? deduplicateFolderRulesRootPath).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = resolveDeduplicateFolderRules(forRoot: root, mounting: mounting)
        let changed = resolved != deduplicateFolderRules
        if changed {
            deduplicateFolderRules = resolved
        }
        if alwaysApply || changed {
            deduplicateSessionStore.applyFolderRules(resolved, forRoot: root)
        }
    }

    /// Opens the folder panel inside the Deduplicate folder and protects what the person picks.
    func chooseProtectedFolder() {
        let root = deduplicateDestinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !root.isEmpty else { return }
        guard let url = folderAccessService.chooseFolder(
            openingAt: URL(fileURLWithPath: root, isDirectory: true),
            prompt: "Choose Folder"
        ) else { return }
        addProtectedFolder(url)
    }

    /// Adds a folder inside the Deduplicate folder to the protected list. Allowed during review: the
    /// review updates at once and nothing is rescanned. A refusal says why in plain words and leaves
    /// the list as it was.
    func addProtectedFolder(_ url: URL) {
        let root = deduplicateFolderRulesRootPath
        guard !root.isEmpty else { return }
        // The folder checks below and the list's identity key both read the filesystem. By the time
        // of a review the scan's scope is closed, so without this the sandbox answers "not a folder".
        let scope = deduplicateSecurityScope(destination: root)
        defer { scope?.close() }
        var rules: DeduplicateFolderRules
        switch deduplicateFolderRulesStore.load(folderPath: root) {
        case .none:
            rules = DeduplicateFolderRules(
                folderPath: URL(fileURLWithPath: root).standardizedFileURL.path,
                savedAt: Date()
            )
        case .loaded(let loaded):
            rules = loaded
        case .unreadable:
            // A new folder is never written over a list that cannot be read.
            refreshDeduplicateFolderRules()
            transientErrorMessage = ProtectedFoldersCopy.blockedUnreadable
            return
        case .rootUnreachable:
            // The list cannot be told apart from another folder's while the folder is out of reach.
            refreshDeduplicateFolderRules()
            transientErrorMessage = ProtectedFoldersCopy.blockedRootUnreachable
            return
        }
        do {
            try rules.addProtectedFolder(url, root: root, now: Date())
        } catch let refusal as DeduplicateFolderRulesError {
            transientErrorMessage = ProtectedFoldersCopy.refusal(for: refusal)
            return
        } catch {
            transientErrorMessage = UserFacingErrorMessage.message(for: error, context: .setup)
            return
        }
        do {
            try deduplicateFolderRulesStore.save(rules)
        } catch {
            transientErrorMessage = ProtectedFoldersCopy.saveFailed
            return
        }
        refreshDeduplicateFolderRules()
    }

    /// Takes a folder off the list. Only on the idle screen (D-PRF-26), so a review in progress
    /// cannot loosen protection by accident.
    func removeProtectedFolder(relativePath: String) {
        guard deduplicateSessionStore.status == .idle else { return }
        let root = deduplicateFolderRulesRootPath
        guard !root.isEmpty else { return }
        let scope = deduplicateSecurityScope(destination: root)
        defer { scope?.close() }
        guard case .loaded(var rules) = deduplicateFolderRulesStore.load(folderPath: root) else { return }
        rules.removeProtectedFolder(relativePath: relativePath, now: Date())
        do {
            try deduplicateFolderRulesStore.save(rules)
        } catch {
            transientErrorMessage = ProtectedFoldersCopy.saveFailed
            return
        }
        refreshDeduplicateFolderRules()
        // Removing the last entry deletes the file without reporting a failure; read it back.
        if case .loaded(let reloaded) = deduplicateFolderRulesStore.load(folderPath: root),
           reloaded.protectedRelativePaths.contains(relativePath) {
            transientErrorMessage = ProtectedFoldersCopy.saveFailed
        }
    }

    /// Deletes a list that cannot be read so a new one can be started. Offered only for that case,
    /// behind a confirmation, and only on the idle screen. A folder that cannot be reached
    /// (`.rootUnreachable`) never qualifies: its list is not known to be broken.
    func resetProtectedFolders() {
        guard deduplicateSessionStore.status == .idle else { return }
        let root = deduplicateFolderRulesRootPath
        guard !root.isEmpty else { return }
        let scope = deduplicateSecurityScope(destination: root)
        defer { scope?.close() }
        switch deduplicateFolderRulesStore.load(folderPath: root) {
        case .unreadable:
            break
        case .rootUnreachable:
            // The drive went away after the card was drawn.
            refreshDeduplicateFolderRules()
            transientErrorMessage = ProtectedFoldersCopy.blockedRootUnreachable
            return
        case .none, .loaded:
            // Nothing is broken any more; show what is there now.
            refreshDeduplicateFolderRules()
            return
        }
        deduplicateFolderRulesStore.remove(folderPath: root)
        refreshDeduplicateFolderRules()
        if deduplicateFolderRules.problems.contains(.unreadable) {
            transientErrorMessage = ProtectedFoldersCopy.saveFailed
        }
    }

    private func restoreDeduplicateDestinationBookmark() {
        guard let bookmark = preferencesStore.bookmark(for: Self.deduplicateDestinationBookmarkKey) else {
            // Never set a Deduplicate folder; nothing to restore.
            return
        }
        // Launch-time restore: never mount (CF-25). An unmounted drive or share
        // is not a missing folder, so keep a /Volumes/ bookmark that does not
        // resolve, the same rule BookmarkPathResolver applies.
        let resolvedBookmark = folderAccessService.resolveBookmark(bookmark, mounting: .never)
        if resolvedBookmark == nil, BookmarkPathResolver.shouldPreserveUnresolvedBookmark(bookmark) {
            return
        }
        if let url = resolvedBookmark?.url,
           bookmarkPathResolver.noteIfMovedToTrash(url, savedAt: bookmark) {
            preferencesStore.removeBookmark(for: Self.deduplicateDestinationBookmarkKey)
            preferencesStore.lastDeduplicateDestinationPath = ""
            return
        }
        // FolderAccessService.resolveBookmark returns a fallback URL
        // built from the stored path when the bookmark data is no
        // longer valid. That URL may point at a folder that no longer
        // exists — checking only `resolveBookmark != nil` would leave
        // a dead path persisted. Validate the resolved URL is still a
        // readable, writable directory before keeping it.
        let isLive: Bool = {
            guard let url = resolvedBookmark?.url else { return false }
            let scope = folderAccessService.scopedAccess(for: [bookmark], mounting: .never)
            let didAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didAccess {
                    url.stopAccessingSecurityScopedResource()
                }
                scope.close()
            }
            do {
                try folderAccessService.validateFolder(url, role: .destination)
                return true
            } catch {
                return false
            }
        }()
        guard let resolvedBookmark, isLive else {
            // Drop both the path and the bookmark so
            // `deduplicateDestinationPath` falls back to the Organize
            // destination instead of silently scanning a stale location.
            preferencesStore.removeBookmark(for: Self.deduplicateDestinationBookmarkKey)
            preferencesStore.lastDeduplicateDestinationPath = ""
            return
        }

        if let current = bookmarkPathResolver.followed(
            resolvedBookmark, savedAt: bookmark, shownPath: preferencesStore.lastDeduplicateDestinationPath
        ) {
            preferencesStore.storeBookmark(current)
        }
        preferencesStore.lastDeduplicateDestinationPath = resolvedBookmark.url.path
    }

    func openDestination() {
        runCoordinator.openDestination()
    }

    func openReport() {
        runCoordinator.openReport()
    }

    func openLogsDirectory() {
        runCoordinator.openLogsDirectory()
    }

    /// The folder Health checks; empty when none is chosen.
    var libraryHealthDestination: String {
        setupStore.destinationPath.isEmpty ? historyStore.destinationRoot : setupStore.destinationPath
    }

    func refreshLibraryHealth() async {
        let destination = libraryHealthDestination
        // No folder, no check: a result would describe nothing (chronoframe-planning#164).
        guard !destination.isEmpty else { return }
        let scope = destinationSecurityScope(destinationRoot: destination)
        defer { scope?.close() }
        await libraryHealthStore.refresh(
            sourceRoot: setupStore.sourcePath,
            destinationRoot: destination,
            folderStructure: preferencesStore.folderStructure
        )
    }

    func performLibraryHealthAction(_ action: LibraryHealthAction) {
        switch action {
        case .runPreview, .refreshDestinationIndex, .reviewUnknownDates:
            guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
            navigate(to: .organize(.run))
            Task { await startPreview(fromSetup: true) }
        case .runDeduplicate:
            selection = .deduplicate
        case .openHistory:
            navigate(to: .organize(.history))
        case .reorganizeDestination:
            guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
            reorganizeDestination(targetStructure: preferencesStore.folderStructure)
        }
    }

    func openSettingsWindow() {
        runCoordinator.openSettingsWindow()
    }

    func openProfilesSettings() {
        settingsSelection = .profiles
        openSettingsWindow()
    }

    /// Keep the composed trial status following the entitlement (T16).
    ///
    /// Every surface that shows an allowance — the workspace indicators and the
    /// License tab — reads `TrialStatusStore`, and entitlement changes arrive
    /// from outside all of them: a purchase or restore from the unlock sheet, a
    /// refund, a Family Sharing revocation through the transaction observer.
    /// Left to the views, each would have to notice separately, and a hidden
    /// one cannot notice at all: an indicator showing "0 of 100 duplicates left"
    /// renders nothing once the customer pays, so it would never see the change
    /// that should remove it. `retryAfterUnlock` does not help either — the
    /// dedupe path deliberately just dismisses and returns, so no run completes
    /// and no ledger moves.
    ///
    /// Observing `objectWillChange` rather than `$state` keeps this off the
    /// store's `private(set)` projection, and the equality check keeps a
    /// purchase's several intermediate publishes from each costing a StoreKit
    /// round-trip.
    private func observeEntitlementForTrialStatus() {
        lastObservedEntitlement = entitlementStore.state
        // The store is read inside the hop rather than captured: it is
        // `@MainActor`, and holding it in an escaping closure would drag a
        // non-Sendable value across isolation.
        trialStatusObservation = entitlementStore.objectWillChange
            .sink { [weak self] _ in
                // Hop first: `objectWillChange` fires before the value lands.
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let current = self.entitlementStore.state
                    guard current != self.lastObservedEntitlement else { return }
                    self.lastObservedEntitlement = current
                    await self.refreshTrialStatusIfMetered()
                }
            }
    }

    /// Re-read the allowance for a metered channel only (T16).
    ///
    /// The workspaces call this rather than the indicator itself: the indicator
    /// renders nothing until the status resolves, so it has no view to hang a
    /// `.task` on at the one moment the refresh is needed.
    func refreshTrialStatusIfMetered() async {
        guard isAppStoreChannel else { return }
        await refreshTrialStatus()
    }

    /// Open Settings on the License tab (free-trial step 5, T16).
    ///
    /// Where the workspace indicator sends someone whose allowance is spent.
    /// Deliberately not a purchase: the unlock belongs behind an explicit
    /// action on a pane that can also explain and restore, not behind a link in
    /// a status line.
    func openLicenseSettings() {
        settingsSelection = .license
        openSettingsWindow()
    }

    func revealHistoryEntry(_ entry: RunHistoryEntry) {
        historyCoordinator.revealHistoryEntry(entry)
    }

    func openHistoryEntry(_ entry: RunHistoryEntry) {
        historyCoordinator.openHistoryEntry(entry)
    }

    /// Revert the transfer described by `entry`'s audit receipt. Switches to the
    /// Run workspace and streams progress + the final summary there.
    func revertHistoryEntry(_ entry: RunHistoryEntry) {
        historyCoordinator.revertHistoryEntry(entry)
    }

    /// The organize receipt of the copy that just finished, when History has
    /// indexed it: a finished transfer whose summary names a receipt that is in
    /// History's list (FRX C-04). Nil for a preview, an undo, a failed run or a
    /// copy whose receipt is not in History.
    var lastCopyUndoEntry: RunHistoryEntry? {
        guard runSessionStore.status == .finished,
              runSessionStore.currentMode == .transfer,
              let receiptPath = runSessionStore.summary?.artifacts.receiptPath
        else { return nil }
        // History lists a folder through its real location, so the same receipt
        // can be spelled differently (/var and /private/var, a symlinked
        // Pictures folder). Match the file name first, then compare locations.
        let receiptURL = URL(fileURLWithPath: receiptPath)
        let receiptName = receiptURL.lastPathComponent
        let resolvedReceiptPath = receiptURL.resolvingSymlinksInPath().path
        return historyStore.entries.first { entry in
            guard entry.kind == .auditReceipt,
                  URL(fileURLWithPath: entry.path).lastPathComponent == receiptName
            else { return false }
            return entry.path == receiptPath
                || URL(fileURLWithPath: entry.path).resolvingSymlinksInPath().path == resolvedReceiptPath
        }
    }

    /// Undo the copy that just finished. This is `revertHistoryEntry` on that
    /// receipt and nothing more: the same hash-checked revert History uses.
    func undoLastCopy() {
        guard let entry = lastCopyUndoEntry else { return }
        revertHistoryEntry(entry)
    }

    /// The destination folder targeted by "Reorganize Destination Now".
    /// Prefers the Organize destination (`setupStore.destinationPath`) over
    /// `historyStore.destinationRoot` (which can point at a dedicated
    /// Deduplicate folder after opening Run History from Deduplicate).
    var reorganizeTargetDestinationPath: String {
        let setupDestination = setupStore.destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !setupDestination.isEmpty {
            return setupDestination
        }
        return historyStore.destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reorganize the current destination so its folder layout matches the
    /// preferred `FolderStructure`. Streams progress through the Run workspace.
    func reorganizeDestination(targetStructure: FolderStructure) {
        guard !runSessionStore.isRunning, !deduplicateSessionStore.isWorking else {
            transientErrorMessage = String(localized: "Stop the current run before reorganizing.", bundle: .module)
            return
        }

        let destination = reorganizeTargetDestinationPath
        guard !destination.isEmpty else {
            transientErrorMessage = String(localized: "Choose a destination folder before reorganizing.", bundle: .module)
            return
        }
        navigate(to: .organize(.run))
        runSessionStore.requestReorganize(
            destinationRoot: destination,
            targetStructure: targetStructure,
            securityScope: destinationSecurityScope(destinationRoot: destination)
        )
    }

    private func organizeSecurityScope() -> SecurityScopedFolderAccess? {
        scopedAccess(forKeys: activeOrganizeBookmarkKeys())
    }

    /// Scope for a watched-source import: the context's own source
    /// bookmark plus the destination bookmarks it captured. Setup,
    /// profile, and manual bookmarks are deliberately not consulted.
    private func watchedImportSecurityScope(for context: WatchedImportContext) -> SecurityScopedFolderAccess? {
        let destinationBookmarks = context.destinationBookmarkKeys.compactMap {
            preferencesStore.bookmark(for: $0)
        }
        return folderAccessService.scopedAccess(for: [context.sourceBookmark] + destinationBookmarks)
    }

    /// Scope for a Photos import: only the captured destination bookmarks. The
    /// staging source lives in the app's own container, so it needs no
    /// security-scoped bookmark.
    private func photosImportSecurityScope(for context: PhotosImportContext) -> SecurityScopedFolderAccess? {
        let destinationBookmarks = context.destinationBookmarkKeys.compactMap {
            preferencesStore.bookmark(for: $0)
        }
        guard !destinationBookmarks.isEmpty else { return nil }
        return folderAccessService.scopedAccess(for: destinationBookmarks)
    }

    /// Staging parent for Photos imports. Debug builds honour
    /// `CHRONOFRAME_PHOTOS_STAGING_DIR` so the low-space path can be exercised
    /// on a small disk image; release builds always use Application Support.
    static func photosStagingParentURL(environment: [String: String]) -> URL {
        #if DEBUG
        if let override = environment["CHRONOFRAME_PHOTOS_STAGING_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        #endif
        return RuntimePaths.applicationSupportDirectory()
            .appendingPathComponent(SourceFolderText.photosStagingFolderName, isDirectory: true)
    }

    private static func makePhotosImportStore() -> PhotosImportStore {
        let staging = photosStagingParentURL(environment: ProcessInfo.processInfo.environment)
        return PhotosImportStore(
            access: PhotosLibraryAccessService(),
            catalog: PhotosCatalogService(),
            exporter: PhotosResourceExportService(),
            stagingParentURL: staging
        )
    }

    private static func makeMediaLookupStore() -> MediaLookupStore {
        var isolated = NSClassFromString("XCTestCase") != nil
        #if CHRONOFRAME_UI_FIXTURES
        isolated = isolated || UITestScenario.isRunningScenario()
        #endif
        let url = mediaLookupIndexURL(isolated: isolated)
        return MediaLookupStore(index: { try MediaLookupIndex(url: url) })
    }

    /// Unit-test and UI-fixture launches get a private temporary index so they
    /// never open or write the real Application Support lookup index.
    static func mediaLookupIndexURL(isolated: Bool) -> URL {
        guard isolated else { return MediaLookupStore.defaultIndexURL() }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("chronoframe-lookup-isolated", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("lookup", isDirectory: true)
            .appendingPathComponent("index.db")
    }

    private func deduplicateSecurityScope(
        destination: String,
        mounting: BookmarkMounting = .allowed
    ) -> SecurityScopedFolderAccess? {
        if hasDedicatedDeduplicateDestinationPath {
            let dedicated = URL(fileURLWithPath: preferencesStore.lastDeduplicateDestinationPath)
                .standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
            let requested = URL(fileURLWithPath: destination)
                .standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
            if dedicated == requested {
                return scopedAccess(forKeys: [Self.deduplicateDestinationBookmarkKey], mounting: mounting)
            }
        }
        return destinationSecurityScope(destinationRoot: destination, mounting: mounting)
    }

    /// Receipt inspection happens after the history scan's scope has closed.
    /// Callers retain this separate lease for the complete read or verification.
    func historyArtifactSecurityScope(destinationRoot: String? = nil) -> SecurityScopedFolderAccess? {
        destinationSecurityScope(destinationRoot: destinationRoot ?? historyStore.destinationRoot)
    }

    /// `mounting: .never` for launch and passive loads; user-started work may
    /// mount the destination's drive or share (CF-25).
    private func destinationSecurityScope(
        destinationRoot: String,
        mounting: BookmarkMounting = .allowed
    ) -> SecurityScopedFolderAccess? {
        guard !destinationRoot.isEmpty else { return nil }
        let archiveKey = PreferencesStore.historyDestinationBookmarkKey(for: destinationRoot)
        let keys = [archiveKey] + activeDestinationBookmarkKeys()
        let matchingKeys = keys.filter { key in
            guard let bookmark = preferencesStore.bookmark(for: key) else { return false }
            let bookmarked = URL(fileURLWithPath: bookmark.path).standardizedFileURL.resolvingSymlinksInPath().path
            let requested = URL(fileURLWithPath: destinationRoot).standardizedFileURL.resolvingSymlinksInPath().path
            return requested == bookmarked || requested.hasPrefix(bookmarked + "/")
        }
        // Refresh stale bookmark data through the existing resolver. Never
        // substitute access to an unrelated current Setup folder.
        let bookmarks = matchingKeys.compactMap { key -> FolderBookmark? in
            guard let bookmark = preferencesStore.bookmark(for: key),
                  let resolved = folderAccessService.resolveBookmark(bookmark, mounting: mounting) else { return nil }
            // A bookmark follows a folder that was thrown away. Saving its Trash path here would
            // hide the move from `BookmarkPathResolver`, which decides what to do about it.
            guard !BookmarkPathResolver.wasMovedToTrash(resolved.url, savedAt: bookmark) else { return nil }
            let current = resolved.refreshedBookmark ?? bookmark
            preferencesStore.storeBookmark(current)
            preferencesStore.storeHistoryDestinationBookmark(current, destinationRoot: destinationRoot)
            return current
        }
        return bookmarks.isEmpty ? nil : folderAccessService.scopedAccess(for: bookmarks, mounting: mounting)
    }

    func reconnectHistoryFolder() async {
        let destination = historyStore.destinationRoot
        guard !destination.isEmpty else { return }
        historyStore.reportReconnectError(nil)
        guard !runSessionStore.isRunning, !deduplicateSessionStore.isWorking else {
            historyStore.reportReconnectError("Finish the current run before reconnecting the archive folder.")
            return
        }
        guard let url = folderAccessService.chooseFolder(startingAt: destination, prompt: "Reconnect Archive Folder") else { return }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        let expected = URL(fileURLWithPath: destination).standardizedFileURL.resolvingSymlinksInPath()
        guard url.standardizedFileURL.resolvingSymlinksInPath().path == expected.path else {
            historyStore.reportReconnectError("You selected \(url.path). Choose \(destination) to reconnect this archive. The archive was not switched.")
            return
        }
        do {
            let service = folderAccessService
            let key = PreferencesStore.historyDestinationBookmarkKey(for: destination)
            let bookmark = try await Task.detached(priority: .userInitiated) {
                try service.validateFolder(url, role: .destination)
                return try service.makeBookmark(for: url, key: key)
            }.value
            guard historyStore.destinationRoot == destination,
                  !runSessionStore.isRunning, !deduplicateSessionStore.isWorking else { return }
            preferencesStore.storeBookmark(bookmark)
            await historyStore.refresh(destinationRoot: destination)
        } catch {
            historyStore.reportReconnectError(UserFacingErrorMessage.message(for: error, context: .history))
        }
    }

    private func activeOrganizeBookmarkKeys() -> [String] {
        activeSourceBookmarkKeys() + activeDestinationBookmarkKeys()
    }

    private func activeSourceBookmarkKeys() -> [String] {
        var keys = [bookmarkPathResolver.bookmarkKey(for: .source, profileName: nil)]
        if setupStore.usingProfile, !setupStore.selectedProfileName.isEmpty {
            keys.append(bookmarkPathResolver.bookmarkKey(for: .source, profileName: setupStore.selectedProfileName))
        }
        keys.append(contentsOf: bookmarkPathResolver.sourceItemKeysInIndexOrder())
        return keys
    }

    private func activeDestinationBookmarkKeys() -> [String] {
        var keys = [bookmarkPathResolver.bookmarkKey(for: .destination, profileName: nil)]
        if setupStore.usingProfile, !setupStore.selectedProfileName.isEmpty {
            keys.append(bookmarkPathResolver.bookmarkKey(for: .destination, profileName: setupStore.selectedProfileName))
        }
        keys.append(Self.deduplicateDestinationBookmarkKey)
        return keys
    }

    func scopedAccess(forKeys keys: [String], mounting: BookmarkMounting = .allowed) -> SecurityScopedFolderAccess? {
        let bookmarks = keys.compactMap { preferencesStore.bookmark(for: $0) }
        guard !bookmarks.isEmpty else { return nil }
        for bookmark in bookmarks where bookmark.key.hasSuffix(".destination") {
            preferencesStore.storeHistoryDestinationBookmark(bookmark, destinationRoot: bookmark.path)
        }
        return folderAccessService.scopedAccess(for: bookmarks, mounting: mounting)
    }

    /// Repopulates the Setup view with a previously-used source path and switches to it.
    /// Clears any active profile selection so the manual source path takes effect.
    func useHistoricalSource(_ record: TransferredSourceRecord) async {
        // CF-31: Setup stays as the run started it until the run ends.
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        await historyCoordinator.useHistoricalSource(record)
    }

    // MARK: - Watched sources

    /// Starts watching registered source folders. Called from the app's
    /// post-launch async hook — never from init, which must not do
    /// filesystem work. UI-test scenarios seed the store directly and
    /// must not have it replaced by the real (empty) registry.
    func startWatchingSources() async {
        #if CHRONOFRAME_UI_FIXTURES
        guard ProcessInfo.processInfo.environment["CHRONOFRAME_UI_TEST_SCENARIO"] == nil else { return }
        #endif
        await sourceWatchCoordinator.start()
    }

    func stopWatchingSources() {
        sourceWatchCoordinator.stop()
    }

    func addWatchedSourceFolder() async {
        await sourceWatchCoordinator.addSourceFolder()
    }

    func addWatchedSource(url: URL) async {
        await sourceWatchCoordinator.addSource(url: url)
    }

    func removeWatchedSource(id: UUID) {
        sourceWatchCoordinator.removeSource(id: id)
    }

    func refreshWatchedSources() {
        sourceWatchCoordinator.refreshAll()
    }

    func ignoreWatchedSourceCurrentItems(id: UUID) async {
        await sourceWatchCoordinator.ignoreCurrentItems(id: id)
    }

    func repickWatchedSource(id: UUID) async {
        await sourceWatchCoordinator.repickSource(id: id)
    }

    func reviewAndImportWatchedSource(id: UUID) async {
        await sourceWatchCoordinator.reviewAndImport(id: id)
    }

    func revealWatchedSource(id: UUID) {
        guard let state = watchedSourcesStore.state(for: id) else { return }
        finderService.revealInFinder(state.source.path)
    }

    // MARK: - Library Guardian

    /// The library Guardian protects — the active Organize destination (or the most
    /// recent history root). Guardian only ever works on an already-organized
    /// library, so it reuses the destination rather than introducing a new picker.
    var guardianLibraryPath: String {
        if !setupStore.destinationPath.isEmpty {
            return setupStore.destinationPath
        }
        return historyStore.destinationRoot
    }

    /// The configured mirror volume path, or empty when none is set.
    var guardianMirrorPath: String {
        preferencesStore.bookmark(for: Self.guardianMirrorBookmarkKey)?.path ?? ""
    }

    /// Resolve a stable Guardian library identity for `path`: a persisted UUID keyed
    /// by the path, plus the volume UUID when the filesystem exposes one. The UUID
    /// keys all of Guardian's Application Support state, so it must stay stable
    /// across launches for the same library.
    func guardianLibraryIdentity(for path: String) -> GuardianLibraryIdentity {
        let defaultsKey = "guardian.libraryUUID." + path
        let uuid: String
        if let existing = identityDefaults.string(forKey: defaultsKey) {
            uuid = existing
        } else {
            uuid = UUID().uuidString
            identityDefaults.set(uuid, forKey: defaultsKey)
        }
        let volumeID = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
        return GuardianLibraryIdentity(libraryUUID: uuid, volumeIdentifier: volumeID)
    }

    private func guardianBookmark(forKey key: String, path: String) -> FolderBookmark {
        // The current engine works from the pinned URLs; the bookmark is carried for
        // the pin-at-action-time contract. Use the stored bookmark when present,
        // otherwise a path-only placeholder so the context is still well-formed.
        preferencesStore.bookmark(for: key) ?? FolderBookmark(key: key, path: path, data: Data())
    }

    /// Configure the store for the current library and run a read-only scan. The
    /// destination scope is held for the whole scan so the probe can read the library.
    func scanGuardianLibrary() async {
        let path = guardianLibraryPath
        guard !path.isEmpty else { return }
        let identity = guardianLibraryIdentity(for: path)
        guardianStore.configure(libraryIdentity: identity, libraryURL: URL(fileURLWithPath: path, isDirectory: true))
        let scope = destinationSecurityScope(destinationRoot: path)
        await guardianStore.scan()
        scope?.close()
    }

    private func syncGuardianStoreWithActiveLibrary() {
        let path = guardianLibraryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guardianStore.syncLibraryRoot(path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true))
    }

    func acceptGuardianTrust() async {
        syncGuardianStoreWithActiveLibrary()
        let scope = destinationSecurityScope(destinationRoot: guardianLibraryPath)
        await guardianStore.acceptSelectedTrust()
        scope?.close()
    }

    func acknowledgeGuardianDeletions() async {
        syncGuardianStoreWithActiveLibrary()
        let scope = destinationSecurityScope(destinationRoot: guardianLibraryPath)
        await guardianStore.acknowledgeSelectedDeletions()
        scope?.close()
    }

    /// True when `pathA` and `pathB` are the same folder or one contains the other,
    /// after resolving symlinks. Guardian uses this to keep the mirror strictly
    /// outside the library it protects.
    private func guardianRootsOverlap(_ pathA: String, _ pathB: String) -> Bool {
        guard !pathA.isEmpty, !pathB.isEmpty else { return false }
        return GuardianMultiRootLock.pathsOverlap(
            GuardianMultiRootLock.canonicalPath(URL(fileURLWithPath: pathA, isDirectory: true)),
            GuardianMultiRootLock.canonicalPath(URL(fileURLWithPath: pathB, isDirectory: true))
        )
    }

    /// Choose the mirror volume folder and persist its bookmark under `guardian.mirror`.
    /// The mirror must be a separate location — never inside the library (or the
    /// library inside it), or a mirror pass would write copies into the protected
    /// library and future scrubs would treat those backups as library media.
    func chooseGuardianMirrorFolder() async {
        guard let url = folderAccessService.chooseFolder(
            startingAt: guardianMirrorPath,
            prompt: "Choose Mirror Folder"
        ) else {
            return
        }
        do {
            try folderAccessService.validateFolder(url, role: .destination)
        } catch {
            transientErrorMessage = UserFacingErrorMessage.message(for: error, context: .setup)
            return
        }
        if guardianRootsOverlap(url.path, guardianLibraryPath) {
            transientErrorMessage = String(localized: "Choose a mirror folder outside your library. The mirror must be a separate location so it never writes into the library it protects.", bundle: .module)
            return
        }
        do {
            let bookmark = try folderAccessService.makeBookmark(for: url, key: Self.guardianMirrorBookmarkKey)
            preferencesStore.storeBookmark(bookmark)
        } catch {
            transientErrorMessage = UserFacingErrorMessage.message(for: error, context: .setup)
        }
    }

    func runGuardianMirror() async {
        syncGuardianStoreWithActiveLibrary()
        let libraryPath = guardianLibraryPath
        let mirrorPath = guardianMirrorPath
        guard !libraryPath.isEmpty, !mirrorPath.isEmpty else { return }
        // Guard against the library having changed to now contain (or sit inside)
        // the previously-chosen mirror — mirroring would then write into the library.
        if guardianRootsOverlap(mirrorPath, libraryPath) {
            transientErrorMessage = String(localized: "The mirror folder is inside your library. Choose a mirror outside the library before mirroring.", bundle: .module)
            return
        }
        let context = GuardianMirrorContext(
            libraryIdentity: guardianLibraryIdentity(for: libraryPath),
            libraryURL: URL(fileURLWithPath: libraryPath, isDirectory: true),
            libraryBookmark: guardianBookmark(forKey: activeDestinationBookmarkKeys().first ?? "guardian.library", path: libraryPath),
            mirrorURL: URL(fileURLWithPath: mirrorPath, isDirectory: true),
            mirrorBookmark: guardianBookmark(forKey: Self.guardianMirrorBookmarkKey, path: mirrorPath)
        )
        let libraryScope = destinationSecurityScope(destinationRoot: libraryPath)
        let mirrorScope = scopedAccess(forKeys: [Self.guardianMirrorBookmarkKey])
        await guardianStore.runMirror(context: context)
        mirrorScope?.close()
        libraryScope?.close()
    }

    func prepareGuardianRestore() async {
        syncGuardianStoreWithActiveLibrary()
        let libraryPath = guardianLibraryPath
        let mirrorPath = guardianMirrorPath
        guard !libraryPath.isEmpty, !mirrorPath.isEmpty else { return }
        let libraryScope = destinationSecurityScope(destinationRoot: libraryPath)
        let mirrorScope = scopedAccess(forKeys: [Self.guardianMirrorBookmarkKey])
        await guardianStore.prepareRestore(
            libraryURL: URL(fileURLWithPath: libraryPath, isDirectory: true),
            mirrorURL: URL(fileURLWithPath: mirrorPath, isDirectory: true)
        )
        mirrorScope?.close()
        libraryScope?.close()
    }

    func runGuardianRestore() async {
        syncGuardianStoreWithActiveLibrary()
        let libraryPath = guardianLibraryPath
        let mirrorPath = guardianMirrorPath
        guard !libraryPath.isEmpty, !mirrorPath.isEmpty else { return }
        // Refuse to run a plan that was reviewed against a different library/mirror
        // (e.g. the Organize destination changed after the restore was reviewed).
        // The store also enforces this when building the context; here we surface a
        // clear message and drop the stale plan so the user re-reviews.
        if let plan = guardianStore.restorePlan,
           plan.libraryRoot != URL(fileURLWithPath: libraryPath, isDirectory: true).path
            || plan.mirrorRoot != URL(fileURLWithPath: mirrorPath, isDirectory: true).path {
            guardianStore.discardRestorePlan()
            transientErrorMessage = String(localized: "The library or mirror changed since this restore was reviewed. Review the restore again before running it.", bundle: .module)
            return
        }
        guard let context = guardianStore.makeRestoreContext(
            libraryIdentity: guardianLibraryIdentity(for: libraryPath),
            libraryURL: URL(fileURLWithPath: libraryPath, isDirectory: true),
            libraryBookmark: guardianBookmark(forKey: activeDestinationBookmarkKeys().first ?? "guardian.library", path: libraryPath),
            mirrorURL: URL(fileURLWithPath: mirrorPath, isDirectory: true),
            mirrorBookmark: guardianBookmark(forKey: Self.guardianMirrorBookmarkKey, path: mirrorPath)
        ) else {
            return
        }
        let libraryScope = destinationSecurityScope(destinationRoot: libraryPath)
        let mirrorScope = scopedAccess(forKeys: [Self.guardianMirrorBookmarkKey])
        await guardianStore.runRestore(context: context)
        mirrorScope?.close()
        libraryScope?.close()
    }

    // MARK: - Apple Photos import

    /// Loads the Photos catalog when the workspace appears, if access is
    /// already granted. Prompting is an explicit user action (`requestPhotosAccess`).
    func preparePhotosWorkspace() {
        photosImportStore.refreshAuthorization()
    }

    func requestPhotosAccess() async {
        await photosImportStore.requestAccess()
    }

    /// Exports the current Photos selection into staging and hands off to the
    /// normal preview → consent → verified-transfer flow, pinning the
    /// destination active at click time. The Photos library is only read.
    func reviewAndImportSelectedPhotos() async {
        guard !runSessionStore.isRunning else { return }
        guard !deduplicateSessionStore.isWorking else {
            transientErrorMessage = String(localized: "Finish the duplicate cleanup before importing from Photos.", bundle: .module)
            return
        }
        guard let context = await photosImportStore.prepareImport(destination: currentDestinationCapture()) else {
            if let message = photosImportStore.statusMessage {
                transientErrorMessage = message
            }
            return
        }
        await previewReviewStore.resetAfterPendingWrites()
        await runCoordinator.startPreview(
            photosImportContext: context,
            editedVersionCounts: photosImportStore.editedVersionCounts
        )
    }

    /// The destination active right now, pinned by Photos prepare and resume.
    func currentDestinationCapture() -> PhotosImportStore.DestinationCapture? {
        let destinationPath = setupStore.destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return PhotosImportStore.DestinationCapture(
            path: destinationPath,
            bookmarkKeys: activeDestinationBookmarkKeys()
        )
    }

    /// Continues an interrupted Photos import from its checkpoint and hands
    /// off to the same preview → consent → verified-transfer flow.
    func resumeInterruptedPhotosImport() async {
        guard !runSessionStore.isRunning else { return }
        guard !deduplicateSessionStore.isWorking else {
            transientErrorMessage = String(localized: "Finish the duplicate cleanup before importing from Photos.", bundle: .module)
            return
        }
        guard let context = await photosImportStore.resumeImport(destination: currentDestinationCapture()) else {
            if let message = photosImportStore.statusMessage {
                transientErrorMessage = message
            }
            return
        }
        await previewReviewStore.resetAfterPendingWrites()
        await runCoordinator.startPreview(
            photosImportContext: context,
            editedVersionCounts: photosImportStore.editedVersionCounts
        )
    }

    func revealTransferredSource(_ record: TransferredSourceRecord) {
        historyCoordinator.revealTransferredSource(record)
    }

    func forgetTransferredSource(_ record: TransferredSourceRecord) {
        historyCoordinator.forgetTransferredSource(record)
    }
}

@MainActor
final class MenuBarStatusManager: NSObject {
    private weak var appState: AppState?
    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()
    /// What the item, its menu and the Dock icon show now.
    private var shownStatus: MenuBarStatus?

    init(appState: AppState) {
        self.appState = appState
        super.init()
        setup()
    }

    func setup() {
        // Skip setup when running unit tests or UI tests to avoid WindowServer/MenuBar hangs in CI
        var skip = NSClassFromString("XCTestCase") != nil
        #if CHRONOFRAME_UI_FIXTURES
        skip = skip || ProcessInfo.processInfo.environment["CHRONOFRAME_UI_TEST_SCENARIO"] != nil
        #endif
        if skip {
            return
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusItem()
        startObserving()
    }

    private func startObserving() {
        guard let appState = appState else { return }

        appState.runSessionStore.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusItem()
            }
            .store(in: &cancellables)

        appState.deduplicateSessionStore.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusItem()
            }
            .store(in: &cancellables)

        appState.watchedSourcesStore.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusItem()
            }
            .store(in: &cancellables)
    }

    private func updateStatusItem() {
        guard let appState = appState, let button = statusItem?.button else { return }

        let runStatus = appState.runSessionStore.status
        let deduplicateStatus = appState.deduplicateSessionStore.status

        // The stores announce every change; redrawing the Dock icon and the
        // menu for each one kept the main thread busy (chronoframe-planning#87).
        let menuBarStatus = MenuBarStatus(
            runStatus: runStatus,
            progress: appState.runSessionStore.progress,
            phase: appState.runSessionStore.currentPhase,
            deduplicateStatus: deduplicateStatus,
            pendingEstimate: appState.watchedSourcesStore.totalPendingEstimate
        )
        guard menuBarStatus != shownStatus else { return }
        shownStatus = menuBarStatus

        if runStatus == .running {
            let progressStr = String(format: "%.0f%%", appState.runSessionStore.progress * 100)
            button.title = " ⚬ \(progressStr)"
            button.image = NSImage(systemSymbolName: "circle.dashed", accessibilityDescription: String(localized: "Chronoframe Running", bundle: .module))
            DockProgressRenderer.update(progress: appState.runSessionStore.progress, isRunning: true)
        } else if deduplicateStatus == .committing {
            button.title = String(localized: " ⚬ Trashing", bundle: .module)
            button.image = NSImage(systemSymbolName: "trash.fill", accessibilityDescription: String(localized: "Chronoframe Deduplicating", bundle: .module))
            DockProgressRenderer.update(progress: 0, isRunning: false)
        } else {
            button.title = ""
            button.image = NSImage(systemSymbolName: "circle", accessibilityDescription: String(localized: "Chronoframe Idle", bundle: .module))
            button.image?.isTemplate = true
            DockProgressRenderer.update(progress: 0, isRunning: false)
        }

        let menu = NSMenu()
        menu.autoenablesItems = false

        if runStatus == .running {
            let item = NSMenuItem(title: String(localized: "Chronoframe: Organizing...", bundle: .module), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)

            let phaseTitle = appState.runSessionStore.currentPhase?.displayTitle ?? String(localized: "Processing", bundle: .module)
            let detailItem = NSMenuItem(title: String(localized: "Phase: \(phaseTitle)", bundle: .module), action: nil, keyEquivalent: "")
            detailItem.isEnabled = false
            menu.addItem(detailItem)
        } else if deduplicateStatus == .committing {
            let item = NSMenuItem(title: String(localized: "Chronoframe: Trashing duplicates...", bundle: .module), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        } else {
            let item = NSMenuItem(title: String(localized: "Chronoframe is Idle", bundle: .module), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)

            let pendingEstimate = appState.watchedSourcesStore.totalPendingEstimate
            if pendingEstimate > 0 {
                let pendingItem = NSMenuItem(
                    title: String(localized: "New items in watched folders: \(pendingEstimate)", bundle: .module),
                    action: nil,
                    keyEquivalent: ""
                )
                pendingItem.isEnabled = false
                menu.addItem(pendingItem)
            }
        }

        menu.addItem(NSMenuItem.separator())

        if runStatus == .running {
            let pauseCancelItem = NSMenuItem(title: String(localized: "Cancel Transfer", bundle: .module), action: #selector(cancelTransferAction), keyEquivalent: "")
            pauseCancelItem.target = self
            menu.addItem(pauseCancelItem)
        } else if deduplicateStatus == .committing {
            let cancelItem = NSMenuItem(title: String(localized: "Cancel Commit", bundle: .module), action: #selector(cancelDedupeAction), keyEquivalent: "")
            cancelItem.target = self
            menu.addItem(cancelItem)
        }

        let openAppItem = NSMenuItem(title: String(localized: "Open Chronoframe", bundle: .module), action: #selector(openAppAction), keyEquivalent: "o")
        openAppItem.target = self
        menu.addItem(openAppItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: String(localized: "Quit Chronoframe", bundle: .module), action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
    }

    @objc private func openAppAction() {
        MainWindowLocator.mainWindow(in: NSApp.windows)?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func cancelTransferAction() {
        appState?.cancelOrganizeRun()
    }

    @objc private func cancelDedupeAction() {
        appState?.cancelDeduplicateRun()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }
}
