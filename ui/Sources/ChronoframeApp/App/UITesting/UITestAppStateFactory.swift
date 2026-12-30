import AppKit
#if CHRONOFRAME_UI_FIXTURES
import Foundation
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import SwiftUI

@MainActor
enum UITestAppStateFactory {
    /// App-owned temporary JSON only: never opens or changes a user's library.
    private static func largeReceiptFixture() -> (root: URL, entry: RunHistoryEntry) {
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReceiptUITest-\(UUID().uuidString)")
            let logs = root.appendingPathComponent(".organize_logs")
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            let receipt = RevertReceipt(schemaVersion: 3, status: "COMPLETED", totalJobs: 10_000,
                transfers: (0..<10_000).map { index in
                    RevertReceiptTransfer(source: "fixture/source/\(index).jpg",
                        dest: root.appendingPathComponent("media/\(index).jpg").path, hash: "fixture")
                })
            let url = logs.appendingPathComponent("audit_receipt_large.json")
            try JSONEncoder().encode(receipt).write(to: url)
            return (root, RunHistoryEntry(kind: .auditReceipt, title: "Audit Receipt", path: url.path, createdAt: .now))
        } catch {
            preconditionFailure("Could not create the large-receipt UI fixture: \(error)")
        }
    }

    /// Unit tests build this state too, with `CFFIXED_USER_HOME` set. cfprefsd does not read it,
    /// so only a suite named with a temporary path stays out of the real ~/Library/Preferences then.
    /// (A path under the isolated home's `Library/Preferences` is written to the real one anyway.)
    static func defaultsSuiteName(
        for scenario: UITestScenario,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        let name = "Chronoframe-UITest-\(scenario.rawValue)"
        guard environment["CFFIXED_USER_HOME"] != nil else { return name }
        return NSTemporaryDirectory() + name
    }

    static func make(scenario: UITestScenario) -> AppState {
        let suiteName = defaultsSuiteName(for: scenario)
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)

        let preferencesStore = PreferencesStore(defaults: defaults)
        // New installs default to Year/Month; every existing scenario keeps the layout its screens were built with.
        preferencesStore.folderStructure = .yyyyMMDD
        let setupStore = SetupStore()
        let runLogStore = RunLogStore(capacity: 500)
        let repository = MockProfilesRepository()
        let folderAccessService = MockFolderAccessService()
        let finderService = MockFinderService()
        let trialFixture = meteredTrialFixture(for: scenario, defaults: defaults)
        let trialEntitlementResolver: (@MainActor () async -> TrialEntitlementSnapshot)?
        if let trialFixture {
            trialEntitlementResolver = {
                await trialFixture.entitlementStore.resolveIfNeeded()
                return TrialEntitlementSnapshot(
                    state: trialFixture.entitlementStore.state,
                    accountKey: trialFixture.snapshot.accountKey
                )
            }
        } else {
            trialEntitlementResolver = nil
        }

        let historyStore: HistoryStore
        let engine: any OrganizerEngine
        let route: AppRoute
        var deduplicateSessionStore: DeduplicateSessionStore? = nil
        /// Groups the scenario accepts once its scan has finished (the lanes fixture only).
        var acceptedAfterScan: [DuplicateCluster] = []
        var watchedSourcesStore: WatchedSourcesStore? = nil
        var photosImportStore: PhotosImportStore? = nil
        var verifyStore: GuardianVerifyStore? = nil
        var folderRulesStore: any DeduplicateFolderRulesStoring = DeduplicateFolderRulesFileStore()

        switch scenario {
        case .setupIncompleteRun:
            historyStore = HistoryStore()
            engine = previewReviewEngine(sourcePath: "", destinationPath: "")
            route = .organize(.run)

        case .setupReady:
            setupStore.sourcePath = "/Volumes/Card/April Session"
            setupStore.destinationPath = "/Volumes/Archive/Chronoframe Library"
            historyStore = HistoryStore(destinationRoot: setupStore.destinationPath)
            engine = previewReviewEngine(sourcePath: setupStore.sourcePath, destinationPath: setupStore.destinationPath)
            route = .organize(.setup)

        case .setupMultiFolder:
            // Three real folders under a scenario-owned temp root, listed the way
            // `SetupCoordinator.applySourceItems` lists a staged multi-folder source
            // (list + "3 folders" label), without running the staging copy.
            let fixture = multiFolderFixture()
            setupStore.sourcePath = fixture.stagingDirectory.path
            setupStore.sourceURL = fixture.stagingDirectory
            setupStore.droppedSourceLabel = SourceItemList.summaryLabel(count: fixture.folders.count)
            setupStore.droppedSourceItemCount = fixture.folders.count
            setupStore.setSourceItems(fixture.folders)
            setupStore.destinationPath = fixture.destination.path
            historyStore = HistoryStore(destinationRoot: setupStore.destinationPath)
            engine = previewReviewEngine(sourcePath: setupStore.sourcePath, destinationPath: setupStore.destinationPath)
            route = .organize(.setup)

        case .runPreviewReview:
            setupStore.sourcePath = "/Volumes/Card/April Session"
            setupStore.destinationPath = "/Volumes/Archive/Chronoframe Library"
            historyStore = HistoryStore(destinationRoot: setupStore.destinationPath)
            engine = previewReviewEngine(sourcePath: setupStore.sourcePath, destinationPath: setupStore.destinationPath)
            route = .organize(.run)

        case .runPreviewOverAllowance:
            // A large plan against an untouched free allowance, so the preview
            // offers a free month and the unlock instead of "Start Copying".
            setupStore.sourcePath = "/Volumes/Card/April Session"
            setupStore.destinationPath = "/Volumes/Archive/Chronoframe Library"
            historyStore = HistoryStore(destinationRoot: setupStore.destinationPath)
            engine = previewReviewEngine(
                sourcePath: setupStore.sourcePath,
                destinationPath: setupStore.destinationPath,
                overAllowance: true
            )
            route = .organize(.run)

        case .runCopyComplete:
            // The destination is a scenario-owned temp folder because a finished
            // run records its source in the destination's transferred-sources log.
            let fixture = multiFolderFixture()
            setupStore.sourcePath = "/Volumes/Card/April Session"
            setupStore.destinationPath = fixture.destination.path
            // The receipt is a real file in the scenario-owned destination: a
            // finished run re-reads History from disk, so a receipt that only
            // existed in memory would vanish and Undo would never render.
            let receiptPath = copyCompleteReceiptPath(destinationPath: setupStore.destinationPath)
            historyStore = HistoryStore(
                entries: [copyCompleteReceiptEntry(receiptPath: receiptPath)],
                destinationRoot: setupStore.destinationPath
            )
            seedCopyCompleteReceiptFile(atPath: receiptPath)
            engine = copyCompleteEngine(
                sourcePath: setupStore.sourcePath,
                destinationPath: setupStore.destinationPath,
                receiptPath: receiptPath
            )
            route = .organize(.run)

        case .previewDateConflict:
            setupStore.sourcePath = "/Volumes/Card/April Session"
            setupStore.destinationPath = "/Volumes/Archive/Chronoframe Library"
            historyStore = HistoryStore(destinationRoot: setupStore.destinationPath)
            engine = previewReviewEngine(sourcePath: setupStore.sourcePath, destinationPath: setupStore.destinationPath, includeDateConflict: true)
            route = .organize(.run)

        case .healthDashboard:
            setupStore.sourcePath = "/Volumes/Card/April Session"
            setupStore.destinationPath = "/Volumes/Archive/Chronoframe Library"
            historyStore = HistoryStore(destinationRoot: setupStore.destinationPath)
            engine = previewReviewEngine(sourcePath: setupStore.sourcePath, destinationPath: setupStore.destinationPath)
            route = .organize(.health)

        case .watchedSources:
            setupStore.destinationPath = "/Volumes/Archive/Chronoframe Library"
            historyStore = HistoryStore(destinationRoot: setupStore.destinationPath)
            engine = previewReviewEngine(sourcePath: "/Volumes/Card/April Session", destinationPath: setupStore.destinationPath)
            watchedSourcesStore = sampleWatchedSourcesStore()
            route = .organize(.sources)

        case .photosImport:
            setupStore.destinationPath = "/Volumes/Archive/Chronoframe Library"
            historyStore = HistoryStore(destinationRoot: setupStore.destinationPath)
            engine = previewReviewEngine(sourcePath: "/Volumes/Card/April Session", destinationPath: setupStore.destinationPath)
            photosImportStore = samplePhotosImportStore()
            route = .photos

        case .historyPopulated:
            setupStore.destinationPath = "/Volumes/Archive/Chronoframe Library"
            if ProcessInfo.processInfo.environment["CHRONOFRAME_UI_TEST_LARGE_RECEIPT"] == "1" {
                let fixture = largeReceiptFixture()
                setupStore.destinationPath = fixture.root.path
                historyStore = HistoryStore(entries: [fixture.entry], destinationRoot: fixture.root.path)
            } else {
                historyStore = HistoryStore(
                    entries: sampleHistoryEntries(),
                    transferredSources: sampleTransferredSources(),
                    destinationRoot: setupStore.destinationPath
                )
            }
            engine = previewReviewEngine(sourcePath: "/Volumes/Card/April Session", destinationPath: setupStore.destinationPath)
            route = .organize(.history)

        case .profilesPopulated:
            repository.profiles = sampleProfiles()
            setupStore.updateProfiles(repository.profiles)
            setupStore.selectProfile(named: "Meridian Travel")
            setupStore.newProfileName = "Weekend Archive"
            historyStore = HistoryStore(destinationRoot: setupStore.destinationPath)
            engine = previewReviewEngine(sourcePath: setupStore.sourcePath, destinationPath: setupStore.destinationPath)
            route = .organize(.setup)

        case .settingsSections, .settingsLayout, .settingsPerformance, .settingsDeduplicate, .settingsLicense, .settingsDiagnostics:
            setupStore.sourcePath = "/Volumes/Card/April Session"
            setupStore.destinationPath = "/Volumes/Archive/Chronoframe Library"
            historyStore = HistoryStore(destinationRoot: setupStore.destinationPath)
            engine = previewReviewEngine(sourcePath: setupStore.sourcePath, destinationPath: setupStore.destinationPath)
            route = .organize(.setup)

        case .verifyFindings:
            // Verify after a check that found every kind of row. There is no Verify
            // route, so the sidebar is selected once the app state exists.
            setupStore.destinationPath = UITestVerifyFixture.libraryPath
            historyStore = HistoryStore(destinationRoot: setupStore.destinationPath)
            engine = previewReviewEngine(sourcePath: "/Volumes/Card/April Session", destinationPath: setupStore.destinationPath)
            verifyStore = UITestVerifyFixture.makeStore()
            route = .organize(.setup)

        case .guidedFirstRun:
            // A person with nothing configured: empty stores, so the guided setup shows.
            historyStore = HistoryStore()
            engine = previewReviewEngine(sourcePath: "", destinationPath: "")
            route = .organize(.setup)

        case .cameraClockSheet, .seeEveryFile, .findAPhoto:
            // Real folders, the real engine: see `runJourney`.
            let fixture = journeyFixture()
            setupStore.sourcePath = fixture.source.path
            setupStore.destinationPath = fixture.destination.path
            historyStore = HistoryStore(destinationRoot: setupStore.destinationPath)
            engine = SwiftOrganizerEngine(authorizer: UnrestrictedTrialAuthorizer(), profilesRepository: repository)
            route = .organize(.run)

        case .deduplicateReviewWide, .deduplicateReviewCompact, .deduplicateReviewSmallestWindow, .deduplicateReviewLanes, .deduplicateReviewProtected:
            let protected = scenario == .deduplicateReviewProtected ? protectedFolderFixture() : nil
            if let protected { folderRulesStore = protected.rulesStore }
            setupStore.destinationPath = protected?.root.path ?? "/Volumes/Archive/Chronoframe Library"
            historyStore = HistoryStore(destinationRoot: setupStore.destinationPath)
            engine = previewReviewEngine(sourcePath: "/Volumes/Card/April Session", destinationPath: setupStore.destinationPath)
            route = .deduplicate
            let lanesFixture = scenario == .deduplicateReviewLanes ? sampleDeduplicateLanesFixture() : nil
            let clusters = lanesFixture?.clusters ?? protected.map {
                // The group the review opens on spans a protected folder and one that can still be protected.
                sampleDeduplicateClusters(root: $0.root.path, openingGroupFolders: [$0.folder, "Phone Imports"])
            } ?? sampleDeduplicateClusters()
            let deduplicateEngine = MockDeduplicateEngine(
                clusters: clusters,
                summary: DeduplicateSummary(
                    clusterCounts: lanesFixture == nil
                        ? [.burst: clusters.count]
                        : [.exactDuplicate: 6, .nearDuplicate: 8],
                    totalRecoverableBytes: clusters.reduce(Int64(0)) { $0 + $1.bytesIfPruned },
                    totalCandidatesScanned: clusters.reduce(0) { $0 + $1.members.count },
                    scanDuration: 4.2
                ),
                identityOverride: lanesFixture.map { fixture in { fixture.identitiesByPath[$0.path] } }
            )
            acceptedAfterScan = lanesFixture?.acceptedClusters ?? []
            if ProcessInfo.processInfo.environment["CHRONOFRAME_UI_TEST_DEDUPE_REFUSAL"] == "1" {
                deduplicateEngine.commitErrorForPlan = { plan in
                    TrialAuthorizationError(refusal: .allowanceSpent(
                        TrialRefusal(meter: .dedupe, requested: plan.items.count, remaining: 0)
                    ))
                }
            }
            deduplicateSessionStore = DeduplicateSessionStore(
                engine: deduplicateEngine,
                runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: defaults),
                // A folder of its own per launch: a scenario must not read a review saved by an
                // earlier scenario (its banner changes the layout under test), and must never
                // touch the real saved reviews in Application Support.
                reviewSnapshotStore: DeduplicateReviewFileSnapshotStore(
                    directory: FileManager.default.temporaryDirectory
                        .appendingPathComponent("ChronoframeUITest-dedupe-reviews-\(UUID().uuidString)", isDirectory: true)
                )
            )
        }

        let runSessionStore = RunSessionStore(engine: engine, logStore: runLogStore, historyStore: historyStore)
        let appStateBox = AppStateBox()
        let showSettingsWindowAction: @MainActor () -> Void = {
            if scenario.opensSettingsOnLaunch {
                guard let appState = appStateBox.value else { return }
                UITestSettingsWindowPresenter.show(appState: appState)
            } else {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
        }

        let appState = AppState(
            route: route,
            preferencesStore: preferencesStore,
            setupStore: setupStore,
            runLogStore: runLogStore,
            historyStore: historyStore,
            runSessionStore: runSessionStore,
            deduplicateSessionStore: deduplicateSessionStore,
            watchedSourcesStore: watchedSourcesStore,
            photosImportStore: photosImportStore,
            verifyStore: verifyStore,
            deduplicateFolderRulesStore: folderRulesStore,
            folderAccessService: folderAccessService,
            finderService: finderService,
            profilesRepository: repository,
            performInitialBootstrap: false,
            trialStatusStore: trialFixture?.store,
            isAppStoreChannel: scenario.usesMeteredTrialUI,
            entitlementStore: trialFixture?.entitlementStore,
            trialEntitlementResolver: trialEntitlementResolver,
            guidedSetupEligible: scenario == .guidedFirstRun,
            identityDefaults: defaults,
            showSettingsWindowAction: showSettingsWindowAction
        )
        appStateBox.value = appState
        if scenario == .profilesPopulated {
            appState.settingsSelection = .profiles
        }
        switch scenario {
        case .settingsSections:
            appState.settingsSelection = .general
        case .settingsLayout:
            appState.settingsSelection = .layout
        case .settingsPerformance:
            appState.settingsSelection = .performance
        case .settingsDeduplicate:
            appState.settingsSelection = .deduplicate
        case .settingsLicense:
            appState.settingsSelection = .license
        case .settingsDiagnostics:
            appState.settingsSelection = .diagnostics
        default:
            break
        }

        if scenario == .runPreviewReview || scenario == .runPreviewOverAllowance || scenario == .runCopyComplete || scenario == .previewDateConflict {
            Task { @MainActor in
                await appState.startPreview()
            }
        }
        if scenario == .cameraClockSheet || scenario == .seeEveryFile || scenario == .findAPhoto {
            Task { @MainActor in
                await runJourney(scenario, appState)
            }
        }
        if let verifyStore {
            appState.selection = .verify
            Task { @MainActor in
                await verifyStore.verify()
            }
        }
        if let deduplicateSessionStore {
            // Only the protected-folders scenario has a list; the others resolve to no rules.
            let destination = setupStore.destinationPath
            deduplicateSessionStore.startScan(configuration: preferencesStore.makeDeduplicateConfiguration(
                destinationPath: destination,
                folderRules: scenario == .deduplicateReviewProtected
                    ? DeduplicateFolderRulesResolver.resolve(folderRulesStore.load(folderPath: destination), root: destination)
                    : ResolvedDeduplicateFolderRules(protectedFolders: [], preferredFolders: [], problems: [])
            ))
            if !acceptedAfterScan.isEmpty {
                // Clusters arrive on the scan stream, so the acceptance waits for the review.
                let accepted = acceptedAfterScan
                Task { @MainActor in
                    var attempts = 0
                    while deduplicateSessionStore.status != .readyToReview, attempts < 400 {
                        try? await Task.sleep(nanoseconds: 25_000_000)
                        attempts += 1
                    }
                    for cluster in accepted {
                        deduplicateSessionStore.acceptSuggestionsForCluster(cluster)
                    }
                }
            }
        }

        return appState
    }

    private struct MeteredTrialFixture {
        let store: TrialStatusStore
        let snapshot: TrialEntitlementSnapshot
        let entitlementStore: EntitlementStore
    }

    /// A stable partial balance for the App Store-only UI. The production
    /// reservation API seeds it, so the fixture exercises the same balance
    /// calculation as a real customer rather than assigning display values.
    private static func meteredTrialFixture(for scenario: UITestScenario, defaults: UserDefaults) -> MeteredTrialFixture? {
        guard scenario.usesMeteredTrialUI else { return nil }

        let accountKey = "chronoframe-ui-test-account"
        let ledger = InMemoryTrialLedger()
        // The over-allowance preview starts from an untouched organize allowance.
        if scenario != .runPreviewOverAllowance {
            seedCharge(
                120,
                meter: .organize,
                runID: "00000000-0000-0000-0000-000000000501",
                ledger: ledger,
                accountKey: accountKey
            )
        }
        seedCharge(
            scenario == .deduplicateReviewLanes
                ? 98
                : (ProcessInfo.processInfo.environment["CHRONOFRAME_UI_TEST_DEDUPE_REFUSAL"] == "1" ? 100 : 4),
            meter: .dedupe,
            runID: "00000000-0000-0000-0000-000000000502",
            ledger: ledger,
            accountKey: accountKey
        )

        let store = TrialStatusStore(ledger: ledger)
        let snapshot = TrialEntitlementSnapshot(state: .locked, accountKey: accountKey)
        store.refresh(entitlement: snapshot.state, accountKey: snapshot.accountKey)
        let entitlementStore = EntitlementStore(
            storeKit: LicenseUITestStoreKit(
                cancelsPurchase: ProcessInfo.processInfo.environment["CHRONOFRAME_UI_TEST_CANCEL_PURCHASE"] == "1",
                missingProduct: ProcessInfo.processInfo.environment["CHRONOFRAME_UI_TEST_MISSING_PRODUCT"] == "1"
            ),
            appTransactionClient: LicenseUITestAppTransaction(),
            defaults: defaults
        )
        return MeteredTrialFixture(store: store, snapshot: snapshot, entitlementStore: entitlementStore)
    }

    private static func seedCharge(
        _ count: Int,
        meter: TrialMeter,
        runID rawRunID: String,
        ledger: InMemoryTrialLedger,
        accountKey: String
    ) {
        guard let runID = UUID(uuidString: rawRunID) else {
            preconditionFailure("Invalid deterministic UI-test run ID")
        }
        do {
            let decision = try ledger.reserve(
                runID: runID,
                accountKey: accountKey,
                meter: meter,
                count: count,
                destinationRoot: "/Volumes/Archive/Chronoframe Library"
            )
            guard decision.isPermitted else {
                preconditionFailure("Deterministic UI-test charge exceeded its allowance")
            }
            try ledger.finalize(runID: runID, actualCount: count)
        } catch {
            preconditionFailure("Could not seed deterministic UI-test trial state: \(error)")
        }
    }

    /// App-owned temporary folders only: three source folders, a staging folder
    /// and a destination. Never opens or changes a user's library.
    private static func multiFolderFixture() -> (folders: [URL], stagingDirectory: URL, destination: URL) {
        do {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("ChronoframeUITest-\(UUID().uuidString)", isDirectory: true)
            let folders = ["April Session", "Weekend Trip", "Family Archive"].map {
                root.appendingPathComponent("Sources", isDirectory: true).appendingPathComponent($0, isDirectory: true)
            }
            let stagingDirectory = root.appendingPathComponent("Staged", isDirectory: true)
            let destination = root.appendingPathComponent("Chronoframe Library", isDirectory: true)
            for url in folders + [stagingDirectory, destination] {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
            return (folders, stagingDirectory, destination)
        } catch {
            preconditionFailure("Could not create the multi-folder UI fixture: \(error)")
        }
    }

    /// A scenario-owned temporary library with one protected folder. The folder has to exist:
    /// a protected folder that cannot be found stops every removal.
    private static func protectedFolderFixture() -> (root: URL, folder: String, rulesStore: DeduplicateFolderRulesFileStore) {
        let folder = "Family Originals"
        do {
            let base = FileManager.default.temporaryDirectory
                .appendingPathComponent("ChronoframeUITest-\(UUID().uuidString)", isDirectory: true)
            let root = base.appendingPathComponent("Chronoframe Library", isDirectory: true)
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(folder, isDirectory: true),
                withIntermediateDirectories: true
            )
            let rulesStore = DeduplicateFolderRulesFileStore(
                directory: base.appendingPathComponent("Folder Rules", isDirectory: true)
            )
            try rulesStore.save(DeduplicateFolderRules(
                folderPath: root.path,
                protectedRelativePaths: [folder],
                savedAt: Date(timeIntervalSinceReferenceDate: 763_948_800)
            ))
            return (root, folder, rulesStore)
        } catch {
            preconditionFailure("Could not create the protected-folder UI fixture: \(error)")
        }
    }

    /// Scenario-owned temporary folders with a few small photos: two new, one exact copy of
    /// one of them, and one the library already holds, so a copy of them records every kind.
    private static func journeyFixture() -> (source: URL, destination: URL) {
        do {
            let base = FileManager.default.temporaryDirectory
                .appendingPathComponent("ChronoframeUITest-\(UUID().uuidString)", isDirectory: true)
            let source = base.appendingPathComponent("April Session", isDirectory: true)
            let destination = base.appendingPathComponent("Chronoframe Library", isDirectory: true)
            let held = destination.appendingPathComponent("2026/04/2026-04-03_001.jpg")
            for folder in [source, held.deletingLastPathComponent()] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            let photos: [(name: String, shade: CGFloat)] = [
                ("IMG_20260401_101010.jpg", 0.2), ("IMG_20260402_111111.jpg", 0.4),
                ("IMG_20260402_120000.jpg", 0.4), ("IMG_20260403_090000.jpg", 0.6),
            ]
            for photo in photos {
                try journeyPhoto(shade: photo.shade).write(to: source.appendingPathComponent(photo.name))
            }
            try journeyPhoto(shade: 0.6).write(to: held)
            return (source, destination)
        } catch {
            preconditionFailure("Could not create the journey UI fixture: \(error)")
        }
    }

    private static func journeyPhoto(shade: CGFloat) throws -> Data {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw CocoaError(.fileWriteUnknown)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(deviceHue: shade, saturation: 0.7, brightness: 0.8, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 32, height: 32).fill()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .jpeg, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    /// Previews, and for the surfaces that read a finished run copies, through the calls the
    /// views make. The end state is the app's own.
    private static func runJourney(_ scenario: UITestScenario, _ appState: AppState) async {
        let run = appState.runSessionStore
        func wait(until condition: () -> Bool) async {
            var attempts = 0
            while !condition(), attempts < 400 {
                try? await Task.sleep(nanoseconds: 25_000_000)
                attempts += 1
            }
        }
        await appState.startPreview(fromSetup: true)
        await wait { run.status == .dryRunFinished }
        await appState.loadPreviewReviewForCurrentRun()
        guard scenario != .cameraClockSheet else { return }

        await appState.startTransfer()
        await wait { run.prompt != nil }
        appState.confirmRunPrompt()
        await wait { run.status == .finished }
        guard scenario == .findAPhoto else { return }

        appState.navigate(to: .organize(.history))
        appState.mediaLookupStore.query.nameContains = "IMG_2026"
        // Find a Photo searches when it appears; this is the same search, for before then.
        await appState.mediaLookupStore.search()
    }

    /// Where the finished copy's receipt lives, named as the engine names it.
    private static func copyCompleteReceiptPath(destinationPath: String) -> String {
        "\(destinationPath)/.organize_logs/audit_receipt_20261128_101500_00000000-0000-0000-0000-000000000601.json"
    }

    private static func copyCompleteReceiptEntry(receiptPath: String) -> RunHistoryEntry {
        RunHistoryEntry(
            kind: .auditReceipt,
            title: "Transfer Receipt",
            path: receiptPath,
            relativePath: ".organize_logs/" + URL(fileURLWithPath: receiptPath).lastPathComponent,
            fileSizeBytes: 2,
            createdAt: Date(timeIntervalSinceReferenceDate: 786_000_000)
        )
    }

    /// Writes a placeholder receipt into the scenario-owned destination. Undo is
    /// only offered, never run, by the evidence renders and the UI tests.
    private static func seedCopyCompleteReceiptFile(atPath receiptPath: String) {
        let url = URL(fileURLWithPath: receiptPath)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("{}".utf8).write(to: url)
        } catch {
            preconditionFailure("Could not create the copy-complete UI fixture receipt: \(error)")
        }
    }

    /// A finished copy: 4,263 found = 4,163 new + 37 exact copies + 63 already
    /// there; 4,200 copied (FRX C-08).
    private static func copyCompleteEngine(
        sourcePath: String,
        destinationPath: String,
        receiptPath: String
    ) -> MockOrganizerEngine {
        // A finished copy is a transfer run, which is what offers Undo.
        let preflight = RunPreflight(
            configuration: RunConfiguration(mode: .transfer, sourcePath: sourcePath, destinationPath: destinationPath),
            resolvedSourcePath: sourcePath,
            resolvedDestinationPath: destinationPath
        )
        let summary = RunSummary(
            status: .finished,
            title: "Copy complete",
            metrics: RunMetrics(
                discoveredCount: 4_263,
                plannedCount: 4_200,
                alreadyInDestinationCount: 63,
                duplicateCount: 37,
                copiedCount: 4_200
            ),
            artifacts: RunArtifactPaths(
                destinationRoot: destinationPath,
                reportPath: "\(destinationPath)/.organize_logs/dry_run_report.csv",
                logFilePath: "\(destinationPath)/.organize_log.txt",
                logsDirectoryPath: "\(destinationPath)/.organize_logs",
                receiptPath: receiptPath
            )
        )
        return MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .events([.startup, .complete(summary)])
        )
    }

    /// One month of the over-allowance plan: new files, and extra copies of files
    /// already in the plan. The month's histogram bar is the two together; the
    /// free-month card counts only the new ones (FRX C-08).
    private struct OverAllowanceMonth {
        let key: String
        let newFiles: Int
        let extraCopies: Int
    }

    /// 14 months ending 2026-10. Every figure on the preview comes from this one
    /// table, so the Timeline header, the selected month and the free-month card
    /// cannot disagree: 17,208 new files plus 1,204 extra copies is the plan's
    /// 18,412. The newest three months have no extra copies, so for them the bar
    /// and the card read the same number.
    private static let overAllowanceMonths: [OverAllowanceMonth] = [
        OverAllowanceMonth(key: "2025-09", newFiles: 1_180, extraCopies: 90),
        OverAllowanceMonth(key: "2025-10", newFiles: 1_290, extraCopies: 100),
        OverAllowanceMonth(key: "2025-11", newFiles: 1_350, extraCopies: 110),
        OverAllowanceMonth(key: "2025-12", newFiles: 1_520, extraCopies: 120),
        OverAllowanceMonth(key: "2026-01", newFiles: 1_410, extraCopies: 105),
        OverAllowanceMonth(key: "2026-02", newFiles: 1_330, extraCopies: 95),
        OverAllowanceMonth(key: "2026-03", newFiles: 1_560, extraCopies: 115),
        OverAllowanceMonth(key: "2026-04", newFiles: 1_620, extraCopies: 120),
        OverAllowanceMonth(key: "2026-05", newFiles: 1_740, extraCopies: 130),
        OverAllowanceMonth(key: "2026-06", newFiles: 1_850, extraCopies: 140),
        OverAllowanceMonth(key: "2026-07", newFiles: 1_264, extraCopies: 79),
        OverAllowanceMonth(key: "2026-08", newFiles: 734, extraCopies: 0),
        OverAllowanceMonth(key: "2026-09", newFiles: 148, extraCopies: 0),
        OverAllowanceMonth(key: "2026-10", newFiles: 212, extraCopies: 0),
    ]

    /// The over-allowance preview: 18,475 found = 18,412 to copy + 63 already
    /// there, a 14-month histogram ending 2026-10, and the new files of every
    /// month to offer for free (FRX C-08).
    private static func overAllowanceEngine(preflight: RunPreflight, destinationPath: String) -> MockOrganizerEngine {
        let months = overAllowanceMonths
        let histogram = months.map { month in
            DateHistogramBucket(
                key: month.key,
                plannedCount: month.newFiles + month.extraCopies,
                samplePaths: ["/Volumes/Card/April Session/\(month.key)/IMG_0001.jpg"]
            )
        }
        let newFiles = months.reduce(0) { $0 + $1.newFiles }
        let extraCopies = months.reduce(0) { $0 + $1.extraCopies }
        let alreadyThere = 63
        let planned = newFiles + extraCopies
        let found = planned + alreadyThere
        let metrics = RunMetrics(
            discoveredCount: found,
            plannedCount: planned,
            alreadyInDestinationCount: alreadyThere,
            duplicateCount: extraCopies,
            dateHistogram: histogram,
            newFilesByMonth: Dictionary(uniqueKeysWithValues: months.map { ($0.key, $0.newFiles) })
        )
        let summary = RunSummary(
            status: .dryRunFinished,
            title: "Preview complete",
            metrics: metrics,
            artifacts: RunArtifactPaths(
                destinationRoot: destinationPath,
                reportPath: "\(destinationPath)/.organize_logs/dry_run_report.csv",
                logFilePath: "\(destinationPath)/.organize_log.txt",
                logsDirectoryPath: "\(destinationPath)/.organize_logs"
            )
        )
        return MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .events([
                .startup,
                .dateHistogram(buckets: histogram),
                .phaseStarted(phase: .discovery, total: found),
                .phaseCompleted(phase: .sourceHashing, result: RunPhaseResult(found: found)),
                .phaseCompleted(
                    phase: .classification,
                    result: RunPhaseResult(newCount: newFiles, alreadyInDestinationCount: alreadyThere, duplicateCount: extraCopies)
                ),
                .copyPlanReady(count: planned),
                .complete(summary),
            ])
        )
    }

    private static func previewReviewEngine(
        sourcePath: String,
        destinationPath: String,
        includeDateConflict: Bool = false,
        overAllowance: Bool = false
    ) -> MockOrganizerEngine {
        let preflight = RunPreflight(
            configuration: RunConfiguration(mode: .preview, sourcePath: sourcePath, destinationPath: destinationPath),
            resolvedSourcePath: sourcePath,
            resolvedDestinationPath: destinationPath
        )

        if overAllowance {
            return overAllowanceEngine(preflight: preflight, destinationPath: destinationPath)
        }

        // Two months, so a person (and the UI tests) can choose a month other than
        // the newest one that is selected on arrival. They sum to the plan's 42.
        let sampleHistogram = [
            DateHistogramBucket(key: "2026-03", plannedCount: 18, samplePaths: ["/Volumes/Card/April Session/pic0.jpg"]),
            DateHistogramBucket(key: "2026-04", plannedCount: 24, samplePaths: ["/Volumes/Card/April Session/pic1.jpg"]),
        ]

        let reviewPath: String?
        if includeDateConflict {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("Chronoframe-PreviewConflict-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let item = PreviewReviewItem(
                    sourcePath: "/Volumes/Card/April Session/IMG_20190714_120000.jpg",
                    identityRawValue: "10_\(String(repeating: "0", count: 128))",
                    resolvedDate: ISO8601DateFormatter().date(from: "2000-01-01T00:00:00Z"),
                    dateSource: .photoMetadata,
                    dateConfidence: .high,
                    plannedDestinationPath: "\(destinationPath)/2000/01/01/2000-01-01_0001.jpg",
                    status: .ready,
                    issues: [.conflictingDates],
                    alternativeDate: DateReviewAlternative(
                        date: ISO8601DateFormatter().date(from: "2019-07-14T00:00:00Z")!,
                        source: .filename
                    )
                )
                let url = root.appendingPathComponent("preview_review_conflict.jsonl")
                try JSONEncoder().encode(item).write(to: url)
                reviewPath = url.path
            } catch {
                preconditionFailure("Could not create the preview conflict UI fixture: \(error)")
            }
        } else {
            reviewPath = nil
        }

        let summary = RunSummary(
            status: .dryRunFinished,
            title: "Preview complete",
            metrics: RunMetrics(
                discoveredCount: 72,
                plannedCount: 42,
                alreadyInDestinationCount: 29,
                duplicateCount: 7,
                hashErrorCount: 1,
                copiedCount: 0,
                failedCount: 0,
                errorCount: 1,
                dateHistogram: sampleHistogram
            ),
            artifacts: RunArtifactPaths(
                destinationRoot: destinationPath,
                reportPath: "\(destinationPath)/.organize_logs/dry_run_report.csv",
                previewReviewPath: reviewPath,
                logFilePath: "\(destinationPath)/.organize_log.txt",
                logsDirectoryPath: "\(destinationPath)/.organize_logs"
            )
        )

        return MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .events([
                .startup,
                .dateHistogram(buckets: sampleHistogram),
                .phaseStarted(phase: .discovery, total: 84),
                .phaseCompleted(phase: .sourceHashing, result: RunPhaseResult(found: 84)),
                .phaseCompleted(
                    phase: .classification,
                    result: RunPhaseResult(
                        newCount: 42,
                        alreadyInDestinationCount: 29,
                        duplicateCount: 7,
                        hashErrorCount: 1
                    )
                ),
                .copyPlanReady(count: 42),
                .issue(RunIssue(severity: .warning, message: "1 file had incomplete metadata")),
                .issue(RunIssue(severity: .error, message: "1 file could not be hashed and needs review")),
                .complete(summary),
            ])
        )
    }

    private static func sampleHistoryEntries() -> [RunHistoryEntry] {
        [
            RunHistoryEntry(
                kind: .dryRunReport,
                title: "Dry Run Report",
                path: "/Volumes/Archive/Chronoframe Library/.organize_logs/dry_run_report.csv",
                relativePath: ".organize_logs/dry_run_report.csv",
                fileSizeBytes: 18_240,
                createdAt: Date(timeIntervalSinceReferenceDate: 764_121_600)
            ),
            RunHistoryEntry(
                kind: .auditReceipt,
                title: "Transfer Receipt",
                path: "/Volumes/Archive/Chronoframe Library/.organize_logs/receipt.json",
                relativePath: ".organize_logs/receipt.json",
                fileSizeBytes: 8_192,
                createdAt: Date(timeIntervalSinceReferenceDate: 764_121_600)
            ),
        ]
    }

    private static func sampleTransferredSources() -> [TransferredSourceRecord] {
        [
            TransferredSourceRecord(
                sourcePath: "/Volumes/Card/April Session",
                firstTransferredAt: Date(timeIntervalSinceReferenceDate: 764_035_200),
                lastTransferredAt: Date(timeIntervalSinceReferenceDate: 764_121_600),
                runCount: 3,
                lastCopiedCount: 42,
                totalCopiedCount: 124
            ),
        ]
    }

    private static func sampleProfiles() -> [Profile] {
        [
            Profile(
                name: "Meridian Travel",
                sourcePath: "/Volumes/Card/Travel",
                destinationPath: "/Volumes/Archive/Travel"
            ),
            Profile(
                name: "Studio Imports",
                sourcePath: "/Volumes/Card/Studio",
                destinationPath: "/Volumes/Archive/Studio"
            ),
        ]
    }

    /// Seeded Photos import browser: authorized access and a fixture album so
    /// the accessibility audit exercises the album picker, asset grid, and
    /// import footer.
    private static func samplePhotosImportStore() -> PhotosImportStore {
        let albums = [
            PhotosAlbumSummary(id: PhotosCatalogWellKnown.allPhotosAlbumID, title: "All Photos", kind: .allPhotos, approximateCount: 6),
            PhotosAlbumSummary(id: "album-favorites", title: "Favorites", kind: .smartAlbum, approximateCount: 2),
        ]
        let base = Date(timeIntervalSince1970: 1_717_000_000)
        var assets: [PhotosAssetSummary] = []
        for index in 0..<6 {
            assets.append(samplePhotosAsset(index: index, base: base))
        }
        let store = PhotosImportStore(
            access: SamplePhotosLibraryAccess(),
            catalog: SamplePhotosCatalog(albums: albums, assets: assets),
            exporter: SamplePhotosExporter(),
            stagingParentURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("UITestPhotosStaging-\(UUID().uuidString)", isDirectory: true)
        )
        store.loadAlbumsIfAuthorized()
        store.toggleSelection("sample-asset-1")
        return store
    }

    // Built in a helper with explicitly-typed locals: a `.map` closure with an
    // inline ternary, string interpolation, and Date arithmetic inside the
    // `PhotosAssetSummary` initializer overwhelms the Swift type-checker.
    private static func samplePhotosAsset(index: Int, base: Date) -> PhotosAssetSummary {
        let kind: PhotosAssetSummary.MediaKind = index % 3 == 0 ? .video : .photo
        let offset: Double = Double(index) * -3600.0
        let created: Date = base.addingTimeInterval(offset)
        let filename: String = "IMG_\(1000 + index).HEIC"
        return PhotosAssetSummary(
            id: "sample-asset-\(index)",
            mediaKind: kind,
            creationDate: created,
            pixelWidth: 4032,
            pixelHeight: 3024,
            originalFilename: filename,
            isFavorite: index == 1,
            isCloudStoredOnly: index == 4
        )
    }

    /// Seeded Sources tab: one folder with pending arrivals, one caught
    /// up, one offline — covers the row states the accessibility audit
    /// should exercise.
    private static func sampleWatchedSourcesStore() -> WatchedSourcesStore {
        let store = WatchedSourcesStore()
        let phoneSync = WatchedSource(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000101") ?? UUID(),
            path: "/Users/scout/Pictures/Phone Sync",
            label: "Phone Sync",
            changeGeneration: 3
        )
        let downloads = WatchedSource(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000102") ?? UUID(),
            path: "/Users/scout/Downloads",
            label: "Downloads",
            changeGeneration: 1
        )
        let sdCard = WatchedSource(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000103") ?? UUID(),
            path: "/Volumes/EOS_CARD/DCIM",
            label: "DCIM",
            changeGeneration: 2
        )
        store.load([phoneSync, downloads, sdCard])
        store.setAvailability(id: phoneSync.id, .available)
        store.applyCompleteScan(id: phoneSync.id, pendingEstimate: 12, capturedAt: Date())
        store.setAvailability(id: downloads.id, .available)
        store.applyCompleteScan(id: downloads.id, pendingEstimate: 0, capturedAt: Date())
        store.setAvailability(id: sdCard.id, .unavailable)
        return store
    }

    /// FRX C-14: six exact groups of three files that share one identity (the first two
    /// are accepted once the scan is in), three high-confidence near-duplicate groups and
    /// five medium ones. With 98 of 100 free removals used, the two reviewed groups hold four
    /// files against two remaining.
    private static func sampleDeduplicateLanesFixture() -> (
        clusters: [DuplicateCluster],
        identitiesByPath: [String: FileIdentity],
        acceptedClusters: [DuplicateCluster]
    ) {
        var clusters: [DuplicateCluster] = []
        var identities: [String: FileIdentity] = [:]
        let groups: [(name: String, kind: ClusterKind, confidence: ConfidenceLevel)] =
            (1...6).map { ("exact-\($0)", .exactDuplicate, .high) }
            + (1...3).map { ("nearly-\($0)", .nearDuplicate, .high) }
            + (1...5).map { ("check-\($0)", .nearDuplicate, .medium) }
        for (index, group) in groups.enumerated() {
            let captureDate = Date(timeIntervalSinceReferenceDate: 763_948_800 + TimeInterval(index * 3_600))
            var members: [PhotoCandidate] = []
            for memberIndex in 0..<3 {
                let size = group.kind == .exactDuplicate
                    ? Int64(2_400_000)
                    : Int64(memberIndex + 1) * 1_024_000
                let path = "/Volumes/Archive/Chronoframe Library/2012-08-\(String(format: "%02d", index + 1))_\(group.name)_\(memberIndex + 1).jpg"
                members.append(PhotoCandidate(
                    path: path,
                    size: size,
                    modificationTime: 763_948_800,
                    captureDate: captureDate,
                    pixelWidth: 4032,
                    pixelHeight: 3024,
                    qualityScore: memberIndex == 0 ? 0.95 : 0.72 - Double(memberIndex) * 0.08,
                    sharpness: memberIndex == 0 ? 0.88 : 0.62,
                    faceScore: memberIndex == 0 ? 0.8 : 0.4
                ))
                if group.kind == .exactDuplicate {
                    identities[path] = FileIdentity(size: size, digest: "lanes-fixture-\(group.name)")
                }
            }
            clusters.append(DuplicateCluster(
                id: UUID(uuidString: "00000000-0000-0000-0001-\(String(format: "%012d", index + 1))") ?? UUID(),
                kind: group.kind,
                members: members,
                suggestedKeeperIDs: [members[0].id],
                bytesIfPruned: members.dropFirst().reduce(Int64(0)) { $0 + $1.size },
                annotation: ClusterAnnotation(confidence: group.confidence, matchReason: MatchReason(kind: group.kind))
            ))
        }
        return (clusters, identities, Array(clusters.prefix(2)))
    }

    private static func sampleDeduplicateClusters(
        root: String = "/Volumes/Archive/Chronoframe Library",
        openingGroupFolders: [String] = []
    ) -> [DuplicateCluster] {
        var clusters: [DuplicateCluster] = []
        for index in 0..<12 {
            let kind: ClusterKind = index.isMultiple(of: 3) ? .nearDuplicate : .burst
            let captureDate = Date(timeIntervalSinceReferenceDate: 763_948_800 + TimeInterval(index * 60))

            var members: [PhotoCandidate] = []
            for memberIndex in 0..<3 {
                let sequence = index * 3 + memberIndex
                let qualityScore = memberIndex == 0 ? 0.95 : 0.72 - Double(memberIndex) * 0.08
                // Index 1 is the first burst, and bursts are listed first.
                let folder = index == 1 && memberIndex < openingGroupFolders.count ? "\(openingGroupFolders[memberIndex])/" : ""
                members.append(PhotoCandidate(
                    path: "\(root)/\(folder)2007-03-21_\(String(format: "%03d", sequence)).jpg",
                    size: Int64(memberIndex + 1) * 1_024_000,
                    modificationTime: 763_948_800,
                    captureDate: captureDate,
                    pixelWidth: 3264,
                    pixelHeight: 2448,
                    qualityScore: qualityScore,
                    sharpness: memberIndex == 0 ? 0.88 : 0.62,
                    faceScore: memberIndex == 0 ? 0.8 : 0.4
                ))
            }

            // The review opens on index 1, the first burst. It is a safe group, so Accept &
            // Next on it selects files to remove; review-only groups start with every photo on
            // Keep (INV-06). Index 2 follows it and carries safety warnings, so the UI test
            // checks that Keep/Delete stays reachable with the warning banner present (BASH-08
            // follow-up). With protected folders the opening group carries the warnings instead.
            let opensSafe = openingGroupFolders.isEmpty
            let annotation: ClusterAnnotation?
            switch index {
            case 1 where opensSafe:
                annotation = ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: kind))
            case opensSafe ? 2 : 1:
                annotation = ClusterAnnotation(
                    confidence: .medium,
                    matchReason: MatchReason(kind: kind),
                    warnings: [.differentFraming(cropDelta: 0.35), .largeTimeGap(seconds: 42)]
                )
            default:
                annotation = nil
            }

            clusters.append(DuplicateCluster(
                id: UUID(uuidString: "00000000-0000-0000-0000-\(String(format: "%012d", index + 1))") ?? UUID(),
                kind: kind,
                members: members,
                suggestedKeeperIDs: [members[0].id],
                bytesIfPruned: members.dropFirst().reduce(Int64(0)) { $0 + $1.size },
                annotation: annotation
            ))
        }
        return clusters
    }
}

private final class AppStateBox {
    var value: AppState?
}

@MainActor
private enum UITestSettingsWindowPresenter {
    private static var settingsWindow: NSWindow?

    static func show(appState: AppState) {
        if let settingsWindow {
            settingsWindow.level = .floating
            settingsWindow.makeKeyAndOrderFront(nil)
            hideMainWindows(except: settingsWindow)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = SettingsView(appState: appState)
            .frame(
                minWidth: DesignTokens.Window.settingsMinWidth,
                idealWidth: max(DesignTokens.Window.settingsIdealWidth, 760),
                minHeight: DesignTokens.Window.settingsMinHeight
            )
            .padding()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Settings")

        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "Settings"
        window.identifier = NSUserInterfaceItemIdentifier("com_apple_SwiftUI_Settings_window")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.level = .floating
        window.setContentSize(NSSize(width: 760, height: 680))
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        hideMainWindows(except: window)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = window
    }

    private static func hideMainWindows(except settingsWindow: NSWindow) {
        for window in NSApp.windows where window !== settingsWindow && window.title == "Chronoframe" {
            window.orderOut(nil)
        }
    }
}

/// Local UI fixtures only. No StoreKit authentication, transaction or ledger reset.
private actor LicenseUITestStoreKit: StoreKitClient {
    let cancelsPurchase: Bool
    let missingProduct: Bool
    private var ownsUnlock = false

    init(cancelsPurchase: Bool, missingProduct: Bool) {
        self.cancelsPurchase = cancelsPurchase
        self.missingProduct = missingProduct
    }

    func product(for productID: String) async -> StoreProductInfo? {
        missingProduct ? nil : StoreProductInfo(productID: productID, displayName: "Chronoframe Unlock", displayPrice: "£14.99")
    }
    func ownedProducts() async -> Result<[OwnedProduct], EntitlementLookupFailure> {
        .success(ownsUnlock ? [OwnedProduct(productID: ChronoframeUnlock.productID, purchaseDate: .now)] : [])
    }
    func purchase(productID: String) async -> PurchaseOutcome {
        if cancelsPurchase { return .userCancelled }
        ownsUnlock = true
        return .purchased
    }
    func sync() async throws { ownsUnlock = true }
    nonisolated func transactionUpdates() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

private struct LicenseUITestAppTransaction: AppTransactionClient {
    func appTransaction() async -> Result<AppTransactionInfo, EntitlementLookupFailure> {
        .success(AppTransactionInfo(originalPurchaseDate: .now, originalAppVersion: "2.0"))
    }
}
#endif
