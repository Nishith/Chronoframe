#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Combine
import Foundation
import XCTest
@testable import ChronoframeApp

final class AppStateTests: XCTestCase {
    @MainActor
    func testVoluntaryPurchaseAndRestoreRefreshLicenseWithoutStartingAnOperation() async {
        for restore in [false, true] {
            let state = UITestAppStateFactory.make(scenario: .settingsLicense)
            await state.refreshTrialStatus()
            XCTAssertTrue(LicenseStatusModel.make(status: state.trialStatusStore.status).showsPurchase)
            XCTAssertNil(state.unlockRefusal)
            await state.entitlementStore.loadProduct()
            XCTAssertEqual(state.entitlementStore.product?.displayPrice, "£14.99")
            if restore {
                await state.entitlementStore.restore()
            } else {
                await state.entitlementStore.purchase()
            }
            await state.refreshTrialStatus()
            XCTAssertTrue(state.trialStatusStore.status.isUnlocked)
            XCTAssertFalse(LicenseStatusModel.make(status: state.trialStatusStore.status).showsPurchase)
            XCTAssertNil(state.unlockRefusal)
            XCTAssertNil(state.runSessionStore.summary)
            XCTAssertFalse(state.deduplicateSessionStore.isWorking)
        }
    }
    @MainActor
    func testUITestScenarioParsesEnvironmentAndMarksSettingsLaunches() {
        XCTAssertEqual(
            UITestScenario.current(environment: ["CHRONOFRAME_UI_TEST_SCENARIO": "historyPopulated"]),
            .historyPopulated
        )
        XCTAssertEqual(
            UITestScenario.current(environment: [:], arguments: ["Chronoframe", "--chronoframe-ui-test-scenario", "setupReady"]),
            .setupReady
        )
        XCTAssertTrue(
            UITestScenario.isRunningScenario(
                environment: [:],
                arguments: ["Chronoframe", "--chronoframe-ui-test-scenario", "setupReady"]
            )
        )
        XCTAssertNil(UITestScenario.current(environment: [:], arguments: []))
        XCTAssertNil(UITestScenario.current(environment: ["CHRONOFRAME_UI_TEST_SCENARIO": "unknown"]))
        XCTAssertTrue(UITestScenario.settingsSections.opensSettingsOnLaunch)
        XCTAssertTrue(UITestScenario.settingsLayout.opensSettingsOnLaunch)
        XCTAssertTrue(UITestScenario.settingsPerformance.opensSettingsOnLaunch)
        XCTAssertTrue(UITestScenario.settingsDeduplicate.opensSettingsOnLaunch)
        XCTAssertTrue(UITestScenario.settingsLicense.opensSettingsOnLaunch)
        XCTAssertTrue(UITestScenario.settingsDiagnostics.opensSettingsOnLaunch)
        XCTAssertTrue(UITestScenario.profilesPopulated.opensSettingsOnLaunch)
        XCTAssertFalse(UITestScenario.setupIncompleteRun.opensSettingsOnLaunch)
        XCTAssertFalse(UITestScenario.setupReady.opensSettingsOnLaunch)
        XCTAssertFalse(UITestScenario.healthDashboard.opensSettingsOnLaunch)
        XCTAssertTrue(UITestScenario.runPreviewReview.usesMeteredTrialUI)
        XCTAssertTrue(UITestScenario.settingsLicense.usesMeteredTrialUI)
        XCTAssertTrue(UITestScenario.deduplicateReviewWide.usesMeteredTrialUI)
        XCTAssertFalse(UITestScenario.setupReady.usesMeteredTrialUI)
    }

    @MainActor
    func testHistoryLoadFeedsLookupStore() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateLookup-\(UUID().uuidString)", isDirectory: true)
        let destination = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let runID = UUID()
        let record = RunOutcomeRecord(
            runID: runID,
            scope: .full,
            sourceKind: .folder,
            receiptRelativePaths: [],
            sourceRoot: "/Users/test/Camera",
            destinationRoot: destination.standardizedFileURL.path,
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            finishedAt: Date(timeIntervalSince1970: 1_700_000_060),
            runStatus: "finished",
            items: [
                RunOutcomeItem(
                    sourcePath: "/Users/test/Camera/IMG_7777.JPG",
                    sourceName: "IMG_7777.JPG",
                    role: .media,
                    identityRawValue: "hash",
                    outcome: .copiedVerified,
                    destinationPath: destination.appendingPathComponent("2024/IMG_7777.JPG").path
                )
            ],
            exclusions: RunDiscoveryExclusions()
        )
        try RunOutcomeRecordIO.write(record, destinationRoot: destination, stem: "20240101_120000_\(runID.uuidString)")

        let harness = AppStateHarness()
        let lookupStore = MediaLookupStore(index: {
            try MediaLookupIndex(url: root.appendingPathComponent("lookup/index.db"))
        })
        let appState = AppState(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            runLogStore: harness.runLogStore,
            historyStore: harness.historyStore,
            runSessionStore: harness.runSessionStore,
            deduplicateSessionStore: harness.deduplicateSessionStore,
            photosImportStore: PhotosImportStore(
                access: AppStatePhotosAccessStub(),
                catalog: AppStatePhotosCatalogStub(),
                exporter: AppStatePhotosExporterStub(),
                stagingParentURL: harness.photosStagingParent
            ),
            mediaLookupStore: lookupStore,
            guardianStore: harness.makeGuardianStore(),
            verifyStore: harness.makeVerifyStore(),
            folderAccessService: harness.folderAccessService,
            finderService: harness.finderService,
            profilesRepository: harness.repository,
            performInitialBootstrap: false,
            restoreBookmarksDuringBootstrap: false,
            volumeClassifier: AppStateHarness.localClassifier
        )
        XCTAssertTrue(appState.mediaLookupStore === lookupStore)

        appState.historyStore.setDestinationRoot(destination.path)
        await appState.historyStore.loadEntries()

        lookupStore.query = MediaLookupQuery(nameContains: "img_7777")
        await lookupStore.search()
        XCTAssertEqual(lookupStore.hits.map(\.sourceName), ["IMG_7777.JPG"])
        XCTAssertEqual(lookupStore.hits.first?.runID, runID)
        XCTAssertNil(lookupStore.statusMessage)
    }

    /// Unit-test and UI-fixture launches must never open the real Application
    /// Support lookup index.
    @MainActor
    func testIsolatedLookupIndexIsNeverTheRealOne() {
        let real = MediaLookupStore.defaultIndexURL()
        let isolated = AppState.mediaLookupIndexURL(isolated: true)
        XCTAssertNotEqual(isolated, real)
        XCTAssertTrue(isolated.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        XCTAssertEqual(AppState.mediaLookupIndexURL(isolated: false), real)
    }

    @MainActor
    func testOpenProfilesSettingsSelectsProfilesTabAndOpensSettingsWindow() {
        let harness = AppStateHarness()
        var settingsOpenCount = 0
        let appState = harness.makeAppState(
            performInitialBootstrap: false,
            showSettingsWindowAction: { settingsOpenCount += 1 }
        )

        XCTAssertEqual(appState.settingsSelection, .general)

        appState.openProfilesSettings()

        XCTAssertEqual(appState.settingsSelection, .profiles)
        XCTAssertEqual(settingsOpenCount, 1)
        XCTAssertEqual(appState.selection, .organize)
    }

    @MainActor
    func testGuidedSetupEligibleDefaultsTrue() {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)
        XCTAssertTrue(appState.guidedSetupEligible)
    }

    @MainActor
    func testEveryExistingScenarioDisablesGuidedSetup() {
        for scenario in UITestScenario.allCases where scenario != .guidedFirstRun {
            XCTAssertFalse(
                UITestAppStateFactory.make(scenario: scenario).guidedSetupEligible,
                "\(scenario.rawValue) must keep its existing screen"
            )
        }

        let guided = UITestAppStateFactory.make(scenario: .guidedFirstRun)
        XCTAssertTrue(guided.guidedSetupEligible)
        XCTAssertEqual(guided.selection, .organize)
        XCTAssertEqual(guided.organizeSubSelection, .setup)
        XCTAssertTrue(guided.setupStore.sourcePath.isEmpty)
        XCTAssertTrue(guided.setupStore.destinationPath.isEmpty)
        XCTAssertTrue(guided.setupStore.sourceItems.isEmpty)
        XCTAssertTrue(guided.setupStore.profiles.isEmpty)
        XCTAssertTrue(guided.historyStore.entries.isEmpty)
    }

    /// The accessibility audit walks the UI tests' own `Scenario` enum, so a screen the app
    /// can stage but that enum leaves out is never audited.
    func testAccessibilityAuditListsEveryUITestScenario() throws {
        let uiTests = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Xcode/UITests/ChronoframeUITests.swift")
        let source = try String(contentsOf: uiTests, encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private enum Scenario: String, CaseIterable {"))
        let end = try XCTUnwrap(source.range(of: "var ", range: start.upperBound..<source.endIndex))
        let listed = Set(
            source[start.upperBound..<end.lowerBound]
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.hasPrefix("case ") }
                .map { String($0.dropFirst("case ".count)) }
        )

        let missing = UITestScenario.allCases.map(\.rawValue).filter { !listed.contains($0) }

        XCTAssertEqual(missing, [], "Not audited: \(missing.joined(separator: ", "))")
    }

    /// The review reads the folder list again when it appears, so the fixture's protected
    /// folder has to exist and be in the list the app state reads, not only in the scan.
    @MainActor
    func testProtectedReviewFixtureKeepsItsProtectionAfterTheFolderListIsReread() async throws {
        let scenario = try XCTUnwrap(UITestScenario(rawValue: "deduplicateReviewProtected"))
        let appState = UITestAppStateFactory.make(scenario: scenario)
        let store = appState.deduplicateSessionStore
        let ready = await waitForCondition(timeoutNanoseconds: 10_000_000_000) { store.status == .readyToReview }
        XCTAssertTrue(ready)

        appState.refreshDeduplicateFolderRules()

        // The review lists bursts first and opens on the first photo of the first one.
        let group = try XCTUnwrap(store.clusters.first { $0.kind == .burst })
        XCTAssertTrue(store.isKeptByProtection(path: group.members[0].path))
        XCTAssertFalse(store.isKeptByProtection(path: group.members[1].path))
        XCTAssertNil(store.protectionBlock)
    }

    /// The UI tests press Accept & Next once on the group the review opens on and then expect
    /// Move to Trash to be on, with the warning box on the group that follows. Accept & Next
    /// confirms the choices as they stand, so that first group has to be a safe one (INV-06).
    @MainActor
    func testReviewFixturesOpenOnAGroupWhoseAcceptanceSelectsFiles() async throws {
        for scenario in [UITestScenario.deduplicateReviewWide, .deduplicateReviewCompact, .deduplicateReviewSmallestWindow] {
            let appState = UITestAppStateFactory.make(scenario: scenario)
            let store = appState.deduplicateSessionStore
            let ready = await waitForCondition(timeoutNanoseconds: 10_000_000_000) { store.status == .readyToReview }
            XCTAssertTrue(ready, scenario.rawValue)
            let shown = DedupeReviewOrder.sorted(store.clusters)
            XCTAssertEqual(store.reviewedDeletionPlan().count, 0, scenario.rawValue)

            store.approveCluster(try XCTUnwrap(shown.first).id)

            XCTAssertEqual(store.reviewedDeletionPlan().count, 2, scenario.rawValue)
            XCTAssertEqual(shown[0].annotation?.warnings, [], scenario.rawValue)
            XCTAssertEqual(shown[1].annotation?.warnings.isEmpty, false, scenario.rawValue)
        }
    }

    @MainActor
    func testUITestDefaultsSuiteIsATemporaryFileDuringUnitTests() throws {
        let name = "Chronoframe-UITest-\(UITestScenario.setupReady.rawValue)"
        // UI tests run the app without CFFIXED_USER_HOME and keep the plain suite name.
        XCTAssertEqual(UITestAppStateFactory.defaultsSuiteName(for: .setupReady, environment: [:]), name)

        let isolated = UITestAppStateFactory.defaultsSuiteName(
            for: .setupReady,
            environment: ["CFFIXED_USER_HOME": "/unused"]
        )
        XCTAssertEqual(isolated, NSTemporaryDirectory() + name)

        // And the preferences really are written there, not to ~/Library/Preferences.
        let defaults = try XCTUnwrap(UserDefaults(suiteName: isolated))
        defaults.set(true, forKey: "written")
        defaults.synchronize()
        let written = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: isolated + ".plist") },
            object: nil
        )
        wait(for: [written], timeout: 10)
    }

    @MainActor
    func testUITestAppStateFactorySeedsHistoryAndProfilesScenarios() {
        let historyState = UITestAppStateFactory.make(scenario: .historyPopulated)

        XCTAssertEqual(historyState.selection, .organize)
        XCTAssertEqual(historyState.organizeSubSelection, .history)
        XCTAssertEqual(historyState.historyStore.destinationRoot, "/Volumes/Archive/Chronoframe Library")
        XCTAssertEqual(historyState.historyStore.entries.map(\.title), ["Dry Run Report", "Transfer Receipt"])
        XCTAssertEqual(historyState.historyStore.transferredSources.count, 1)
        XCTAssertEqual(historyState.historyStore.transferredSources.first?.sourcePath, "/Volumes/Card/April Session")

        let profilesState = UITestAppStateFactory.make(scenario: .profilesPopulated)

        XCTAssertEqual(profilesState.selection, .organize)
        XCTAssertEqual(profilesState.settingsSelection, .profiles)
        XCTAssertTrue(profilesState.setupStore.usingProfile)
        XCTAssertEqual(profilesState.setupStore.selectedProfileName, "Meridian Travel")
        XCTAssertEqual(profilesState.setupStore.newProfileName, "Weekend Archive")
        XCTAssertEqual(profilesState.setupStore.profiles.map(\.name), ["Meridian Travel", "Studio Imports"])

        let incompleteRunState = UITestAppStateFactory.make(scenario: .setupIncompleteRun)

        XCTAssertEqual(incompleteRunState.selection, .organize)
        XCTAssertEqual(incompleteRunState.organizeSubSelection, .run)
        XCTAssertTrue(incompleteRunState.setupStore.sourcePath.isEmpty)
        XCTAssertTrue(incompleteRunState.setupStore.destinationPath.isEmpty)

        let healthState = UITestAppStateFactory.make(scenario: .healthDashboard)

        XCTAssertEqual(healthState.selection, .organize)
        XCTAssertEqual(healthState.organizeSubSelection, .health)
        XCTAssertEqual(healthState.setupStore.destinationPath, "/Volumes/Archive/Chronoframe Library")

        XCTAssertEqual(UITestAppStateFactory.make(scenario: .settingsSections).settingsSelection, .general)
        XCTAssertEqual(UITestAppStateFactory.make(scenario: .settingsLayout).settingsSelection, .layout)
        XCTAssertEqual(UITestAppStateFactory.make(scenario: .settingsPerformance).settingsSelection, .performance)
        XCTAssertEqual(UITestAppStateFactory.make(scenario: .settingsDeduplicate).settingsSelection, .deduplicate)
        let licenseState = UITestAppStateFactory.make(scenario: .settingsLicense)
        XCTAssertEqual(licenseState.settingsSelection, .license)
        XCTAssertTrue(licenseState.isAppStoreChannel)
        XCTAssertEqual(licenseState.trialStatusStore.status.remaining(for: .organize), 380)
        XCTAssertEqual(licenseState.trialStatusStore.status.remaining(for: .dedupe), 96)
        XCTAssertEqual(UITestAppStateFactory.make(scenario: .settingsDiagnostics).settingsSelection, .diagnostics)
    }

    @MainActor
    func testUITestAppStateFactoryStartsPreviewForRunScenario() async {
        let appState = UITestAppStateFactory.make(scenario: .runPreviewReview)

        let finished = await waitForCondition(timeoutNanoseconds: 2_000_000_000) {
            appState.runSessionStore.summary?.status == .dryRunFinished
        }

        XCTAssertTrue(finished)
        XCTAssertEqual(appState.selection, .organize)
        XCTAssertEqual(appState.organizeSubSelection, .run)
        XCTAssertEqual(appState.runSessionStore.summary?.metrics.plannedCount, 42)
        XCTAssertEqual(
            appState.runSessionStore.summary?.artifacts.reportPath,
            "/Volumes/Archive/Chronoframe Library/.organize_logs/dry_run_report.csv"
        )
    }

    @MainActor
    func testBootstrapRestoresManualBookmarksAndRefreshesHistory() throws {
        let harness = AppStateHarness()
        let newCard = FileManager.default.temporaryDirectory
            .appendingPathComponent("NewCard-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: newCard, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: newCard) }
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.source", path: "/Volumes/OldCard", data: Data([0x01]))
        )
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.destination", path: "/Volumes/OldArchive", data: Data([0x02]))
        )
        harness.folderAccessService.resolvedBookmarks["manual.source"] = ResolvedFolderBookmark(
            url: newCard,
            refreshedBookmark: FolderBookmark(key: "manual.source", path: newCard.path, data: Data([0x11]))
        )
        harness.folderAccessService.resolvedBookmarks["manual.destination"] = ResolvedFolderBookmark(
            url: URL(fileURLWithPath: "/Volumes/NewArchive"),
            refreshedBookmark: FolderBookmark(key: "manual.destination", path: "/Volumes/NewArchive", data: Data([0x22]))
        )

        let appState = harness.makeAppState()

        XCTAssertEqual(appState.setupStore.sourcePath, newCard.path)
        XCTAssertEqual(appState.setupStore.destinationPath, "/Volumes/NewArchive")
        XCTAssertEqual(appState.preferencesStore.lastManualSourcePath, newCard.path)
        XCTAssertEqual(appState.preferencesStore.lastManualDestinationPath, "/Volumes/NewArchive")
        XCTAssertEqual(appState.preferencesStore.bookmark(for: "manual.source")?.path, newCard.path)
        XCTAssertEqual(appState.preferencesStore.bookmark(for: "manual.destination")?.path, "/Volumes/NewArchive")
        XCTAssertEqual(appState.historyStore.destinationRoot, "/Volumes/NewArchive")
    }

    // MARK: - A saved folder that was moved to the Trash (chronoframe-planning#104)

    /// A bookmark follows its folder, so one that was thrown away resolves
    /// inside the Trash. The app forgets it and says which folder.
    @MainActor
    func testBootstrapForgetsADeduplicateFolderThatIsNowInTheTrash() {
        let harness = AppStateHarness()
        saveTrashedFolder(harness, key: "deduplicate.destination", name: "Old Scan")
        harness.preferencesStore.lastDeduplicateDestinationPath = "/Users/someone/Desktop/Old Scan"

        let appState = harness.makeAppState()

        XCTAssertEqual(harness.preferencesStore.lastDeduplicateDestinationPath, "")
        XCTAssertNil(harness.preferencesStore.bookmark(for: "deduplicate.destination"))
        XCTAssertEqual(
            appState.transientErrorMessage,
            "“Old Scan” is in the Trash, so Chronoframe stopped using it. Put it back, then choose it again."
        )
    }

    @MainActor
    func testBootstrapForgetsATrashedDestinationAndBlocksOnATrashedSource() {
        let harness = AppStateHarness()
        saveTrashedFolder(harness, key: "manual.source", name: "Old Card")
        saveTrashedFolder(harness, key: "manual.destination", name: "Old Library")
        harness.preferencesStore.lastManualSourcePath = "/Users/someone/Desktop/Old Card"
        harness.preferencesStore.lastManualDestinationPath = "/Users/someone/Desktop/Old Library"

        let appState = harness.makeAppState()

        XCTAssertEqual(appState.setupStore.sourcePath, "")
        XCTAssertEqual(appState.setupStore.destinationPath, "", "A copy must never go to the Trash")
        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.isInTrash), [true])
        XCTAssertFalse(appState.canStartRun)
        XCTAssertEqual(harness.preferencesStore.lastManualDestinationPath, "")
        XCTAssertNil(harness.preferencesStore.bookmark(for: "manual.destination"))
        XCTAssertEqual(appState.historyStore.destinationRoot, "")
        XCTAssertTrue(appState.transientErrorMessage?.contains("“Old Library” is in the Trash") == true)
        XCTAssertTrue(appState.transientErrorMessage?.contains("“Old Card” is in the Trash. Put it back") == true)
    }

    /// As above, with what the system hands back for a folder that moved: a refreshed bookmark that
    /// names the Trash path. Nothing read on the way to the Trash check may save it, or the check
    /// sees a folder that was in the Trash when it was chosen (chronoframe-planning#168).
    @MainActor
    func testBootstrapNeverSavesTheTrashPathOfATrashedDestination() {
        let harness = AppStateHarness()
        let saved = "/Users/someone/Desktop/Old Library"
        let trashed = "/Users/someone/.Trash/Old Library"
        let historyKey = PreferencesStore.historyDestinationBookmarkKey(for: saved)
        // Storing a destination also stores the History copy of its bookmark.
        harness.preferencesStore.storeBookmark(FolderBookmark(key: "manual.destination", path: saved, data: Data([0x07])))
        harness.preferencesStore.lastManualDestinationPath = saved
        for key in ["manual.destination", historyKey] {
            harness.folderAccessService.resolvedBookmarks[key] = ResolvedFolderBookmark(
                url: URL(fileURLWithPath: trashed),
                refreshedBookmark: FolderBookmark(key: key, path: trashed, data: Data([0x77]))
            )
        }

        let appState = harness.makeAppState()

        XCTAssertEqual(appState.setupStore.destinationPath, "", "A copy must never go to the Trash")
        XCTAssertEqual(harness.preferencesStore.lastManualDestinationPath, "")
        let paths = harness.preferencesStore.bookmarkKeys(withPrefix: "")
            .compactMap { harness.preferencesStore.bookmark(for: $0)?.path }
        XCTAssertFalse(paths.contains { $0.contains(".Trash") }, "saved: \(paths)")
        XCTAssertEqual(
            appState.transientErrorMessage,
            "“Old Library” is in the Trash, so Chronoframe stopped using it. Put it back, then choose it again."
        )
    }

    /// A folder the person chose inside the Trash on purpose is left alone.
    @MainActor
    func testBootstrapKeepsAFolderThatWasAlreadyInTheTrashWhenChosen() {
        let harness = AppStateHarness()
        let path = "/Users/someone/.Trash/Sorting"
        harness.preferencesStore.lastManualDestinationPath = path
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.destination", path: path, data: Data([0x02]))
        )
        harness.folderAccessService.resolvedBookmarks["manual.destination"] = ResolvedFolderBookmark(
            url: URL(fileURLWithPath: path), refreshedBookmark: nil
        )

        let appState = harness.makeAppState()

        XCTAssertEqual(appState.setupStore.destinationPath, path)
        XCTAssertNil(appState.transientErrorMessage)
    }

    /// Launch recovery takes the lock only in a folder that is there. Taking it
    /// in a missing one would create the folder, or raise an access alert.
    @MainActor
    func testBootstrapRecoveryDoesNotCreateAMissingFolder() throws {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let missing = parent.appendingPathComponent("Gone", isDirectory: true)
        let harness = AppStateHarness()
        harness.preferencesStore.lastDeduplicateDestinationPath = missing.path

        let appState = harness.makeAppState()

        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
        XCTAssertNil(appState.transientErrorMessage)
    }

    /// Restoring a previously trashed folder and reselecting it must keep the
    /// folder selected even after switching to a profile and clearing it.
    @MainActor
    func testReselectingRestoredFolderSurvivesProfileSwitch() async throws {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("restored-trash-\(UUID().uuidString)", isDirectory: true)
        let restoredFolder = parent.appendingPathComponent("Old Library", isDirectory: true)
        try FileManager.default.createDirectory(at: restoredFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }

        let harness = AppStateHarness()
        harness.preferencesStore.lastManualDestinationPath = restoredFolder.path
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.destination", path: restoredFolder.path, data: Data([0x07]))
        )
        harness.folderAccessService.resolvedBookmarks["manual.destination"] = ResolvedFolderBookmark(
            url: URL(fileURLWithPath: "/Users/someone/.Trash/Old Library"), refreshedBookmark: nil
        )

        let appState = harness.makeAppState()
        appState.setupStore.updateProfiles([
            Profile(name: "Travel", sourcePath: "/tmp/travel-src", destinationPath: "/tmp/travel-dst")
        ])
        XCTAssertEqual(appState.setupStore.destinationPath, "")

        // User restores the folder from Trash and selects it again.
        harness.folderAccessService.resolvedBookmarks["manual.destination"] = ResolvedFolderBookmark(
            url: restoredFolder, refreshedBookmark: nil
        )
        await appState.selectDestinationFolder(restoredFolder)
        XCTAssertEqual(appState.setupStore.destinationPath, restoredFolder.path)
        XCTAssertEqual(harness.preferencesStore.lastManualDestinationPath, restoredFolder.path)

        // Switching to a profile and back to manual paths must keep the restored destination.
        appState.useProfile(named: "Travel")
        appState.clearSelectedProfile()
        XCTAssertEqual(appState.setupStore.destinationPath, restoredFolder.path)
        XCTAssertEqual(harness.preferencesStore.lastManualDestinationPath, restoredFolder.path)
    }

    @MainActor
    func testProfileRestoreForgetsTrashedSourceAndDestination() {
        let harness = AppStateHarness()
        saveTrashedFolder(harness, key: "profile.Trip.source", name: "Trip Card")
        saveTrashedFolder(harness, key: "profile.Trip.destination", name: "Trip Library")

        let appState = harness.makeAppState()
        appState.setupStore.updateProfiles([
            Profile(
                name: "Trip",
                sourcePath: "/Users/someone/Desktop/Trip Card",
                destinationPath: "/Users/someone/Desktop/Trip Library"
            )
        ])
        appState.useProfile(named: "Trip")

        XCTAssertEqual(appState.setupStore.sourcePath, "")
        XCTAssertNil(appState.setupStore.sourceURL)
        XCTAssertEqual(appState.setupStore.destinationPath, "")
    }

    @MainActor
    private func saveTrashedFolder(_ harness: AppStateHarness, key: String, name: String) {
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: key, path: "/Users/someone/Desktop/\(name)", data: Data([0x07]))
        )
        harness.folderAccessService.resolvedBookmarks[key] = ResolvedFolderBookmark(
            url: URL(fileURLWithPath: "/Users/someone/.Trash/\(name)"), refreshedBookmark: nil
        )
    }

    @MainActor
    func testBootstrapRestoresDeduplicateFolderBookmark() {
        let harness = AppStateHarness()
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "deduplicate.destination", path: "/Volumes/OldDedupe", data: Data([0x03]))
        )
        harness.folderAccessService.resolvedBookmarks["deduplicate.destination"] = ResolvedFolderBookmark(
            url: URL(fileURLWithPath: "/Volumes/NewDedupe"),
            refreshedBookmark: FolderBookmark(key: "deduplicate.destination", path: "/Volumes/NewDedupe", data: Data([0x33]))
        )

        let appState = harness.makeAppState()

        XCTAssertEqual(appState.deduplicateDestinationPath, "/Volumes/NewDedupe")
        XCTAssertEqual(harness.preferencesStore.lastDeduplicateDestinationPath, "/Volumes/NewDedupe")
        XCTAssertEqual(harness.preferencesStore.bookmark(for: "deduplicate.destination")?.path, "/Volumes/NewDedupe")
    }

    @MainActor
    func testDeduplicateFolderPickerStoresIndependentPathAndBookmark() async {
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = "/Volumes/Organize"
        harness.folderAccessService.nextChosenFolder = URL(fileURLWithPath: "/Volumes/Dedupe")
        let appState = harness.makeAppState(performInitialBootstrap: false)

        await appState.chooseDeduplicateDestinationFolder()

        XCTAssertEqual(harness.setupStore.destinationPath, "/Volumes/Organize")
        XCTAssertEqual(harness.preferencesStore.lastDeduplicateDestinationPath, "/Volumes/Dedupe")
        XCTAssertEqual(appState.deduplicateDestinationPath, "/Volumes/Dedupe")
        XCTAssertEqual(harness.folderAccessService.chooseFolderCalls.count, 1, "Picker must not double-prompt")
        XCTAssertEqual(harness.folderAccessService.chooseFolderCalls.last?.startingAt, "/Volumes/Organize")
        XCTAssertEqual(harness.folderAccessService.chooseFolderCalls.last?.prompt, "Choose Deduplicate Folder")
        XCTAssertEqual(harness.folderAccessService.bookmarkURLs, [URL(fileURLWithPath: "/Volumes/Dedupe")])
        XCTAssertEqual(harness.preferencesStore.bookmark(for: "deduplicate.destination")?.path, "/Volumes/Dedupe")
    }

    @MainActor
    func testChooseDeduplicateFolderRefusesNetworkVolumeAndStoresNothing() async {
        #if DEBUG
        NASCapability.isEnabledOverride = false
        defer { NASCapability.isEnabledOverride = nil }
        #endif
        let harness = AppStateHarness()
        harness.preferencesStore.lastDeduplicateDestinationPath = "/Volumes/Existing"
        harness.folderAccessService.nextChosenFolder = URL(fileURLWithPath: "/Volumes/Share/Photos")
        let appState = harness.makeAppState(performInitialBootstrap: false, volumeClassifier: AppStateHarness.remoteClassifier)

        await appState.chooseDeduplicateDestinationFolder()

        XCTAssertEqual(
            appState.transientErrorMessage,
            "Choose a folder on this Mac or an attached drive. Deduplicate can't move files on a network share to the Trash safely yet, so nothing was changed."
        )
        XCTAssertTrue(harness.folderAccessService.bookmarkURLs.isEmpty, "A refused folder must not be bookmarked")
        XCTAssertNil(harness.preferencesStore.bookmark(for: "deduplicate.destination"))
        XCTAssertEqual(harness.preferencesStore.lastDeduplicateDestinationPath, "/Volumes/Existing")
    }

    @MainActor
    func testUseDeduplicateHistoryFolderRefusesNetworkVolume() {
        #if DEBUG
        NASCapability.isEnabledOverride = false
        defer { NASCapability.isEnabledOverride = nil }
        #endif
        let harness = AppStateHarness()
        harness.preferencesStore.lastDeduplicateDestinationPath = "/Volumes/Existing"
        let appState = harness.makeAppState(performInitialBootstrap: false, volumeClassifier: AppStateHarness.remoteClassifier)

        appState.useDeduplicateHistoryFolder(DeduplicateFolderHistoryRecord(
            folderPath: "/Volumes/Share/Photos",
            lastRunAt: Date(),
            runCount: 1,
            lastDeletedCount: 2,
            lastFailedCount: 0,
            lastBytesReclaimed: 1_024,
            totalDeletedCount: 2,
            totalFailedCount: 0,
            totalBytesReclaimed: 1_024,
            lastReceiptPath: nil,
            lastHardDelete: false
        ))

        XCTAssertEqual(
            appState.transientErrorMessage,
            "Choose a folder on this Mac or an attached drive. Deduplicate can't move files on a network share to the Trash safely yet, so nothing was changed."
        )
        XCTAssertTrue(harness.folderAccessService.bookmarkURLs.isEmpty)
        XCTAssertNil(harness.preferencesStore.bookmark(for: "deduplicate.destination"))
        XCTAssertEqual(harness.preferencesStore.lastDeduplicateDestinationPath, "/Volumes/Existing")
    }

    @MainActor
    func testStartDeduplicateScanRefusesNetworkFallbackDestination() {
        #if DEBUG
        NASCapability.isEnabledOverride = false
        defer { NASCapability.isEnabledOverride = nil }
        #endif
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = "/Volumes/Share/Organized"
        let appState = harness.makeAppState(performInitialBootstrap: false, volumeClassifier: AppStateHarness.remoteClassifier)
        XCTAssertFalse(appState.hasDedicatedDeduplicateDestinationPath)
        XCTAssertEqual(appState.deduplicateDestinationPath, "/Volumes/Share/Organized")

        appState.startDeduplicateScan()

        XCTAssertNil(harness.deduplicateEngine.lastScanConfiguration, "A refused folder must never reach the engine")
        XCTAssertEqual(
            appState.transientErrorMessage,
            "Choose a folder on this Mac or an attached drive. Deduplicate can't move files on a network share to the Trash safely yet, so nothing was changed."
        )
    }

    /// Regression for review rec #2: bookmark-creation failure used to be
    /// swallowed via `try?`, leaving the path persisted with no bookmark.
    /// The picker must now leave the path unchanged and surface a
    /// transient error so the user knows the folder didn't take.
    @MainActor
    func testChooseDeduplicateDestinationSurfacesBookmarkCreationFailure() async {
        let harness = AppStateHarness()
        harness.preferencesStore.lastDeduplicateDestinationPath = "/Volumes/Existing"
        harness.folderAccessService.nextChosenFolder = URL(fileURLWithPath: "/Volumes/NewFolder")
        harness.folderAccessService.bookmarkCreationFailures["deduplicate.destination"] = AppTestFailure.expectedFailure("disk full")
        let appState = harness.makeAppState(performInitialBootstrap: false)

        await appState.chooseDeduplicateDestinationFolder()

        XCTAssertNotNil(appState.transientErrorMessage, "Bookmark failure must surface a transient error")
        XCTAssertEqual(
            harness.preferencesStore.lastDeduplicateDestinationPath,
            "/Volumes/Existing",
            "Path must remain unchanged when the bookmark could not be created"
        )
        XCTAssertNil(harness.preferencesStore.bookmark(for: "deduplicate.destination"))
    }

    /// Regression for review rec #1: when the stored bookmark no longer
    /// resolves (folder deleted, volume unmounted), bootstrap must drop
    /// both the bookmark and the path so future scans fall back to the
    /// Organize destination instead of silently scanning a dead path.
    @MainActor
    func testBootstrapClearsDeduplicateDestinationWhenBookmarkResolutionFails() {
        let harness = AppStateHarness()
        harness.preferencesStore.lastDeduplicateDestinationPath = "/Users/someone/Gone"
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "deduplicate.destination", path: "/Users/someone/Gone", data: Data([0x09]))
        )
        harness.folderAccessService.bookmarkResolutionFailures.insert("deduplicate.destination")

        let appState = harness.makeAppState()

        XCTAssertEqual(harness.preferencesStore.lastDeduplicateDestinationPath, "")
        XCTAssertNil(harness.preferencesStore.bookmark(for: "deduplicate.destination"))
        XCTAssertFalse(appState.hasDedicatedDeduplicateDestinationPath)
    }

    /// CF-25: launch restore never mounts, so a Deduplicate folder on an
    /// unmounted drive or share does not resolve. That is not a missing
    /// folder: the bookmark and path stay, so reconnecting restores them.
    @MainActor
    func testBootstrapKeepsUnmountedVolumeDeduplicateDestinationWithoutMounting() {
        let harness = AppStateHarness()
        harness.preferencesStore.lastDeduplicateDestinationPath = "/Volumes/NAS/Photos"
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "deduplicate.destination", path: "/Volumes/NAS/Photos", data: Data([0x0A]))
        )
        harness.folderAccessService.bookmarkResolutionFailures.insert("deduplicate.destination")

        let appState = harness.makeAppState()

        XCTAssertEqual(harness.preferencesStore.lastDeduplicateDestinationPath, "/Volumes/NAS/Photos")
        XCTAssertNotNil(harness.preferencesStore.bookmark(for: "deduplicate.destination"))
        XCTAssertTrue(appState.hasDedicatedDeduplicateDestinationPath)
        let requests = harness.folderAccessService.mountingRequests.filter { $0.key == "deduplicate.destination" }
        XCTAssertFalse(requests.isEmpty)
        XCTAssertTrue(requests.allSatisfy { $0.mounting == .never })
    }

    /// CF-25: every bookmark launch restores (manual paths, session scope,
    /// Verify folder) resolves without mounting.
    @MainActor
    func testBootstrapRestoresBookmarksWithoutMounting() {
        let harness = AppStateHarness()
        harness.preferencesStore.lastManualSourcePath = "/Volumes/Card"
        harness.preferencesStore.lastManualDestinationPath = "/Volumes/NAS/Archive"
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.source", path: "/Volumes/Card", data: Data([0x01]))
        )
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.destination", path: "/Volumes/NAS/Archive", data: Data([0x02]))
        )

        _ = harness.makeAppState()

        let requests = harness.folderAccessService.mountingRequests
        XCTAssertTrue(requests.contains { $0.key == "manual.source" })
        XCTAssertTrue(requests.contains { $0.key == "manual.destination" })
        XCTAssertTrue(
            requests.allSatisfy { $0.mounting == .never },
            "Launch must not mount a share: \(requests.filter { $0.mounting != .never }.map(\.key))"
        )
    }

    /// Production-realistic version of the above: `FolderAccessService`
    /// returns a fallback URL even when the bookmark data is invalid,
    /// so `resolveBookmark` is non-nil and the prior nil-only guard
    /// would have silently kept the dead path. The new liveness check
    /// hits `validateFolder`, which throws for a missing folder, and
    /// that path must be cleared.
    @MainActor
    func testBootstrapClearsDeduplicateDestinationWhenFolderNoLongerExists() {
        let harness = AppStateHarness()
        let deadPath = "/Volumes/Vanished"
        harness.preferencesStore.lastDeduplicateDestinationPath = deadPath
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "deduplicate.destination", path: deadPath, data: Data([0x11]))
        )
        // Mock matches production: resolveBookmark returns a fallback
        // ResolvedFolderBookmark; only validateFolder reveals the
        // folder is gone.
        harness.folderAccessService.validationFailures[deadPath] = FolderValidationError.pathDoesNotExist(
            role: .destination,
            path: deadPath
        )

        let appState = harness.makeAppState()

        XCTAssertEqual(
            harness.preferencesStore.lastDeduplicateDestinationPath,
            "",
            "Stale path must clear when validateFolder reports the folder is gone"
        )
        XCTAssertNil(harness.preferencesStore.bookmark(for: "deduplicate.destination"))
        XCTAssertFalse(appState.hasDedicatedDeduplicateDestinationPath)
    }

    @MainActor
    func testBootstrapHoldsSecurityScopeWhileValidatingDeduplicateBookmark() {
        let harness = AppStateHarness()
        let dedicatedPath = "/Volumes/DedicatedDedupe"
        harness.preferencesStore.lastDeduplicateDestinationPath = dedicatedPath
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "deduplicate.destination", path: dedicatedPath, data: Data([0x22]))
        )

        let appState = harness.makeAppState()

        XCTAssertEqual(harness.preferencesStore.lastDeduplicateDestinationPath, dedicatedPath)
        XCTAssertTrue(appState.hasDedicatedDeduplicateDestinationPath)
        XCTAssertTrue(
            harness.folderAccessService.openScopesAtValidation.contains { openScopes in
                openScopes.contains(["deduplicate.destination"])
            },
            "Dedicated Deduplicate bookmark must be validated inside an active security scope (CF-26)"
        )
        XCTAssertFalse(
            harness.folderAccessService.openScopedAccessKeys.contains(["deduplicate.destination"]),
            "Temporary validation scope must close after bootstrap validation completes"
        )
    }

    /// Review rec #4: explicit "Use Organize Destination" affordance
    /// drops the dedicated dedupe folder and reverts to the fallback.
    @MainActor
    func testClearDeduplicateDestinationFolderRevertsToOrganizeFallback() {
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = "/Volumes/Organize"
        harness.preferencesStore.lastDeduplicateDestinationPath = "/Volumes/Dedupe"
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "deduplicate.destination", path: "/Volumes/Dedupe", data: Data([0x10]))
        )
        let appState = harness.makeAppState(performInitialBootstrap: false)

        XCTAssertTrue(appState.hasDedicatedDeduplicateDestinationPath)

        appState.clearDeduplicateDestinationFolder()

        XCTAssertFalse(appState.hasDedicatedDeduplicateDestinationPath)
        XCTAssertEqual(appState.deduplicateDestinationPath, "/Volumes/Organize")
        XCTAssertNil(harness.preferencesStore.bookmark(for: "deduplicate.destination"))
    }

    /// Review rec #14: Reveal in Finder for the dedupe folder.
    @MainActor
    func testRevealDeduplicateDestinationCallsFinderService() {
        let harness = AppStateHarness()
        harness.preferencesStore.lastDeduplicateDestinationPath = "/Volumes/Dedupe"
        let appState = harness.makeAppState(performInitialBootstrap: false)

        appState.revealDeduplicateDestinationInFinder()

        XCTAssertEqual(harness.finderService.revealedPaths, ["/Volumes/Dedupe"])
    }

    @MainActor
    func testOpenDeduplicateRunHistoryLoadsDedupeReceipts() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeHistory-\(UUID().uuidString)", isDirectory: true)
        let logsDirectory = temporaryDirectory.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let receipt = logsDirectory.appendingPathComponent("dedupe_audit_receipt_20260525_070101_FA24.json")
        try "{}".write(to: receipt, atomically: true, encoding: .utf8)

        let harness = AppStateHarness()
        harness.preferencesStore.lastDeduplicateDestinationPath = temporaryDirectory.path
        let appState = harness.makeAppState(performInitialBootstrap: false)

        await appState.openDeduplicateRunHistory()

        XCTAssertEqual(appState.selection, .organize)
        XCTAssertEqual(appState.organizeSubSelection, .history)
        XCTAssertEqual(harness.historyStore.destinationRoot, temporaryDirectory.path)
        XCTAssertEqual(harness.historyStore.entries.map(\.kind), [.dedupeAuditReceipt])
        XCTAssertEqual(
            harness.historyStore.entries.first.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path },
            receipt.standardizedFileURL.path
        )
    }

    @MainActor
    func testUseDeduplicateHistoryFolderSelectsAvailableFolderAndStoresBookmark() throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("HistoryFolder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let harness = AppStateHarness()
        harness.preferencesStore.storeBookmark(FolderBookmark(
            key: "deduplicate.destination",
            path: "/Volumes/Old",
            data: Data([0x01])
        ))
        let appState = harness.makeAppState(performInitialBootstrap: false)

        appState.useDeduplicateHistoryFolder(DeduplicateFolderHistoryRecord(
            folderPath: temporaryDirectory.path,
            lastRunAt: Date(),
            runCount: 1,
            lastDeletedCount: 2,
            lastFailedCount: 0,
            lastBytesReclaimed: 1_024,
            totalDeletedCount: 2,
            totalFailedCount: 0,
            totalBytesReclaimed: 1_024,
            lastReceiptPath: nil,
            lastHardDelete: false
        ))

        XCTAssertEqual(appState.deduplicateDestinationPath, temporaryDirectory.path)
        XCTAssertEqual(harness.folderAccessService.bookmarkURLs.map(\.path), [temporaryDirectory.path])
        XCTAssertEqual(harness.preferencesStore.bookmark(for: "deduplicate.destination")?.path, temporaryDirectory.path)
        XCTAssertNil(appState.transientErrorMessage)
    }

    @MainActor
    func testUseDeduplicateHistoryFolderPreservesExistingFolderWhenBookmarkCreationFails() {
        let harness = AppStateHarness()
        harness.preferencesStore.lastDeduplicateDestinationPath = "/Volumes/ExistingDedupe"
        harness.folderAccessService.bookmarkCreationFailures["deduplicate.destination"] =
            AppTestFailure.expectedFailure("bookmark denied")
        let appState = harness.makeAppState(performInitialBootstrap: false)

        appState.useDeduplicateHistoryFolder(DeduplicateFolderHistoryRecord(
            folderPath: "/Volumes/HistoryDedupe",
            lastRunAt: Date(),
            runCount: 1,
            lastDeletedCount: 2,
            lastFailedCount: 0,
            lastBytesReclaimed: 1_024,
            totalDeletedCount: 2,
            totalFailedCount: 0,
            totalBytesReclaimed: 1_024,
            lastReceiptPath: nil,
            lastHardDelete: false
        ))

        XCTAssertEqual(appState.deduplicateDestinationPath, "/Volumes/ExistingDedupe")
        XCTAssertEqual(harness.preferencesStore.lastDeduplicateDestinationPath, "/Volumes/ExistingDedupe")
        XCTAssertNil(harness.preferencesStore.bookmark(for: "deduplicate.destination"))
        XCTAssertNotNil(appState.transientErrorMessage)
    }

    @MainActor
    func testUseDeduplicateHistoryFolderReportsMissingFolder() {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)
        let missingPath = "/Volumes/Missing-\(UUID().uuidString)"
        harness.folderAccessService.validationFailures[missingPath] =
            FolderValidationError.pathDoesNotExist(role: .destination, path: missingPath)

        appState.useDeduplicateHistoryFolder(DeduplicateFolderHistoryRecord(
            folderPath: missingPath,
            lastRunAt: Date(),
            runCount: 1,
            lastDeletedCount: 2,
            lastFailedCount: 0,
            lastBytesReclaimed: 1_024,
            totalDeletedCount: 2,
            totalFailedCount: 0,
            totalBytesReclaimed: 1_024,
            lastReceiptPath: nil,
            lastHardDelete: false
        ))

        XCTAssertEqual(
            appState.transientErrorMessage,
            "That Deduplicate folder is no longer available. Choose it again to continue."
        )
    }

    // MARK: - Use on a recent Deduplicate folder (chronoframe-planning#124)

    /// The sandboxed app can only reach an earlier folder through its own bookmark.
    @MainActor
    func testUseResolvesTheRecentFolderBookmarkAndOpensTheFolder() throws {
        let folder = try makeTemporaryFolder("Recent")
        let harness = AppStateHarness()
        let recents = recentBookmarks(harness)
        recents.store(FolderBookmark(key: "x", path: folder.path, data: Data([0x11])), forFolder: folder.path)
        let appState = harness.makeAppState(performInitialBootstrap: false)

        appState.useDeduplicateHistoryFolder(historyRecord(folder.path))

        XCTAssertNil(appState.transientErrorMessage)
        XCTAssertEqual(appState.deduplicateDestinationPath, folder.path)
        XCTAssertEqual(harness.preferencesStore.bookmark(for: "deduplicate.destination")?.path, folder.path)
        let key = DeduplicateRecentFolderBookmarks.key(for: folder.path)
        XCTAssertTrue(harness.folderAccessService.scopedAccessRequests.contains([key]))
        XCTAssertEqual(
            harness.folderAccessService.openScopesAtValidation.first,
            [[key]],
            "The folder is checked inside its bookmark's scope"
        )
        XCTAssertTrue(harness.folderAccessService.openScopedAccessKeys.isEmpty, "The scope is closed afterwards")
        XCTAssertTrue(harness.folderAccessService.openingAtCalls.isEmpty, "No picker is needed")
    }

    /// An entry recorded by an older build has no bookmark, and the sandbox refuses the plain path.
    @MainActor
    func testUseWithoutABookmarkAsksToChooseTheFolderAgain() throws {
        let folder = try makeTemporaryFolder("Older")
        let harness = AppStateHarness()
        harness.preferencesStore.lastDeduplicateDestinationPath = "/Volumes/Existing"
        harness.folderAccessService.validationFailures[folder.path] =
            FolderValidationError.unreadable(role: .destination, path: folder.path)
        let appState = harness.makeAppState(performInitialBootstrap: false)

        appState.useDeduplicateHistoryFolder(historyRecord(folder.path))

        XCTAssertEqual(harness.folderAccessService.openingAtCalls.map(\.directory.path), [folder.path])
        XCTAssertEqual(
            harness.folderAccessService.openingAtMessages,
            ["Choose “Older” again to let Chronoframe open it."]
        )
        XCTAssertNil(appState.transientErrorMessage, "The folder is there, so it is not called unavailable")
        XCTAssertEqual(harness.preferencesStore.lastDeduplicateDestinationPath, "/Volumes/Existing", "Cancelled")
    }

    @MainActor
    func testChoosingTheFolderAgainOpensItAndRemembersItsBookmark() throws {
        let folder = try makeTemporaryFolder("Older")
        let harness = AppStateHarness()
        let record = historyRecord(folder.path)
        _ = UserDefaultsDeduplicateRunHistoryStore(defaults: harness.defaults).recordRun(
            destinationPath: folder.path,
            summary: DeduplicateCommitSummary(
                deletedCount: 1, failedCount: 0, bytesReclaimed: 1, receiptPath: nil, hardDelete: false
            ),
            completedAt: Date()
        )
        let store = DeduplicateSessionStore(
            engine: harness.deduplicateEngine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: harness.defaults)
        )
        harness.folderAccessService.bookmarkResolutionFailures = [DeduplicateRecentFolderBookmarks.key(for: folder.path)]
        // Refused as a plain path; the folder the panel returns is granted.
        harness.folderAccessService.validationFailuresOnce[folder.path] =
            FolderValidationError.unreadable(role: .destination, path: folder.path)
        harness.folderAccessService.nextChosenFolder = folder
        let appState = harness.makeAppState(deduplicateSessionStore: store, performInitialBootstrap: false)

        appState.useDeduplicateHistoryFolder(record)

        XCTAssertNil(appState.transientErrorMessage)
        XCTAssertEqual(appState.deduplicateDestinationPath, folder.path)
        XCTAssertEqual(
            harness.preferencesStore.bookmark(for: DeduplicateRecentFolderBookmarks.key(for: folder.path))?.path,
            folder.path,
            "The next Use needs no panel"
        )
    }

    @MainActor
    func testUseRefreshesAStaleRecentFolderBookmark() throws {
        let folder = try makeTemporaryFolder("Stale")
        let harness = AppStateHarness()
        let key = DeduplicateRecentFolderBookmarks.key(for: folder.path)
        harness.preferencesStore.storeBookmark(FolderBookmark(key: key, path: folder.path, data: Data([0x01])))
        harness.folderAccessService.resolvedBookmarks[key] = ResolvedFolderBookmark(
            url: folder,
            refreshedBookmark: FolderBookmark(key: key, path: folder.path, data: Data([0x02]))
        )
        // Keep the refreshed data: the Deduplicate folder's own bookmark can't be made.
        harness.folderAccessService.bookmarkCreationFailures["deduplicate.destination"] =
            AppTestFailure.expectedFailure("bookmark denied")
        let appState = harness.makeAppState(performInitialBootstrap: false)

        appState.useDeduplicateHistoryFolder(historyRecord(folder.path))

        XCTAssertEqual(harness.preferencesStore.bookmark(for: key)?.data, Data([0x02]))
    }

    /// chronoframe-planning#104: a bookmark follows its folder into the Trash.
    @MainActor
    func testUseDoesNotFollowARecentFolderIntoTheTrash() {
        let harness = AppStateHarness()
        harness.preferencesStore.lastDeduplicateDestinationPath = "/Volumes/Existing"
        let path = "/Users/someone/Desktop/Old Scan"
        let key = DeduplicateRecentFolderBookmarks.key(for: path)
        harness.preferencesStore.storeBookmark(FolderBookmark(key: key, path: path, data: Data([0x01])))
        harness.folderAccessService.resolvedBookmarks[key] = ResolvedFolderBookmark(
            url: URL(fileURLWithPath: "/Users/someone/.Trash/Old Scan")
        )
        let appState = harness.makeAppState(performInitialBootstrap: false)

        appState.useDeduplicateHistoryFolder(historyRecord(path))

        XCTAssertEqual(
            appState.transientErrorMessage,
            "“Old Scan” is in the Trash, so Chronoframe stopped using it. Put it back, then choose it again."
        )
        XCTAssertEqual(harness.preferencesStore.lastDeduplicateDestinationPath, "/Volumes/Existing")
        XCTAssertNil(harness.preferencesStore.bookmark(for: "deduplicate.destination"))
        XCTAssertNil(harness.preferencesStore.bookmark(for: key))
        XCTAssertTrue(harness.folderAccessService.openingAtCalls.isEmpty)
    }

    /// A bookmark follows a renamed folder. Using it where it is now is fine;
    /// doing that without saying so is not.
    @MainActor
    func testUseSaysAFolderWasRenamedAndRecordsItsNewPath() throws {
        let moved = try makeTemporaryFolder("Photos Old")
        let oldPath = moved.deletingLastPathComponent().appendingPathComponent("Photos").path
        let harness = AppStateHarness()
        let history = UserDefaultsDeduplicateRunHistoryStore(defaults: harness.defaults)
        _ = history.recordRun(
            destinationPath: oldPath,
            summary: DeduplicateCommitSummary(
                deletedCount: 1, failedCount: 0, bytesReclaimed: 1, receiptPath: nil, hardDelete: false
            ),
            completedAt: Date()
        )
        let store = DeduplicateSessionStore(engine: harness.deduplicateEngine, runHistoryStore: history)
        let oldKey = DeduplicateRecentFolderBookmarks.key(for: oldPath)
        harness.preferencesStore.storeBookmark(FolderBookmark(key: oldKey, path: oldPath, data: Data([0x01])))
        harness.folderAccessService.resolvedBookmarks[oldKey] = ResolvedFolderBookmark(url: moved)
        let appState = harness.makeAppState(deduplicateSessionStore: store, performInitialBootstrap: false)

        appState.useDeduplicateHistoryFolder(historyRecord(oldPath))

        XCTAssertEqual(appState.deduplicateDestinationPath, moved.path)
        XCTAssertEqual(
            appState.transientErrorMessage,
            "“Photos” was moved or renamed and is now at \(moved.path). Chronoframe is using it there."
        )
        XCTAssertEqual(store.runHistory.map(\.folderPath), [moved.path], "The old row is replaced")
        XCTAssertEqual(history.load(), store.runHistory)
        XCTAssertNil(harness.preferencesStore.bookmark(for: oldKey))
        XCTAssertNotNil(
            harness.preferencesStore.bookmark(for: DeduplicateRecentFolderBookmarks.key(for: moved.path))
        )
    }

    @MainActor
    func testRecentFolderBookmarksFollowTheListsCap() {
        let harness = AppStateHarness()
        let recents = recentBookmarks(harness)
        let history = UserDefaultsDeduplicateRunHistoryStore(defaults: harness.defaults, limit: 2)
        let summary = DeduplicateCommitSummary(
            deletedCount: 1, failedCount: 0, bytesReclaimed: 1, receiptPath: nil, hardDelete: false
        )
        for path in ["/Volumes/One", "/Volumes/Two", "/Volumes/Three"] {
            let records = history.recordRun(destinationPath: path, summary: summary, completedAt: Date())
            recents.remember(folderPath: path, keeping: records)
        }

        XCTAssertEqual(
            Set(harness.preferencesStore.bookmarkKeys(withPrefix: DeduplicateRecentFolderBookmarks.keyPrefix)),
            Set(["/Volumes/Two", "/Volumes/Three"].map(DeduplicateRecentFolderBookmarks.key(for:)))
        )
    }

    /// The bookmark is made when the run is recorded, while the app can still reach the folder.
    @MainActor
    func testACleanupBookmarksItsFolder() async {
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = "/dest"
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [
                PhotoCandidate(path: "/dest/keep.jpg", size: 100, modificationTime: 0, qualityScore: 0.9),
                PhotoCandidate(path: "/dest/copy.jpg", size: 100, modificationTime: 0, qualityScore: 0.4),
            ],
            suggestedKeeperIDs: ["/dest/keep.jpg"],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
        )
        harness.deduplicateEngine.clustersToEmit = [cluster]
        harness.deduplicateEngine.commitEvents = [
            .started(totalToDelete: 1),
            .complete(DeduplicateCommitSummary(
                deletedCount: 1, failedCount: 0, bytesReclaimed: 100, receiptPath: nil, hardDelete: false
            )),
        ]
        let appState = harness.makeAppState(performInitialBootstrap: false)
        appState.startDeduplicateScan()
        let scanned = await waitForCondition { harness.deduplicateSessionStore.status == .readyToReview }
        XCTAssertTrue(scanned)
        harness.deduplicateSessionStore.acceptSuggestionsForCluster(cluster)

        appState.commitDeduplicateDecisions()
        let committed = await waitForCondition { harness.deduplicateSessionStore.status == .completed }
        XCTAssertTrue(committed)

        XCTAssertEqual(
            harness.preferencesStore.bookmark(for: DeduplicateRecentFolderBookmarks.key(for: "/dest"))?.path,
            "/dest"
        )
    }

    /// The sidebar run count and Undo Center read History's entries (planning#142).
    @MainActor
    func testACleanupReloadsHistory() async throws {
        let folder = try makeTemporaryFolder("cleanup-history")
        let logs = folder.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = folder.path
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: ["keep.jpg", "copy.jpg"].map {
                PhotoCandidate(path: folder.appendingPathComponent($0).path, size: 100, modificationTime: 0)
            },
            suggestedKeeperIDs: [folder.appendingPathComponent("keep.jpg").path],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
        )
        harness.deduplicateEngine.clustersToEmit = [cluster]
        harness.deduplicateEngine.commitEvents = [
            .started(totalToDelete: 1),
            .complete(DeduplicateCommitSummary(
                deletedCount: 1, failedCount: 0, bytesReclaimed: 100, receiptPath: nil, hardDelete: false
            )),
        ]
        let appState = harness.makeAppState(performInitialBootstrap: false)
        appState.historyStore.setDestinationRoot(folder.path)
        await appState.historyStore.loadEntries()
        XCTAssertTrue(appState.historyStore.entries.isEmpty)
        appState.startDeduplicateScan()
        let scanned = await waitForCondition { harness.deduplicateSessionStore.status == .readyToReview }
        XCTAssertTrue(scanned)
        harness.deduplicateSessionStore.acceptSuggestionsForCluster(cluster)
        // The receipt the real engine would have written during the cleanup.
        try Data("{}".utf8).write(to: logs.appendingPathComponent("dedupe_audit_receipt_20260101_000000.json"))

        appState.commitDeduplicateDecisions()

        let reloaded = await waitForCondition { !appState.historyStore.entries.isEmpty }
        XCTAssertTrue(reloaded, "History must list the cleanup without being reopened")
    }

    @MainActor
    private func recentBookmarks(_ harness: AppStateHarness) -> DeduplicateRecentFolderBookmarks {
        DeduplicateRecentFolderBookmarks(
            preferencesStore: harness.preferencesStore,
            folderAccessService: harness.folderAccessService
        )
    }

    private func makeTemporaryFolder(_ name: String) throws -> URL {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("recent-\(UUID().uuidString)", isDirectory: true)
        let folder = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: parent) }
        return URL(fileURLWithPath: folder.path, isDirectory: true)
    }

    private func historyRecord(_ path: String) -> DeduplicateFolderHistoryRecord {
        DeduplicateFolderHistoryRecord(
            folderPath: path,
            lastRunAt: Date(),
            runCount: 1,
            lastDeletedCount: 2,
            lastFailedCount: 0,
            lastBytesReclaimed: 1_024,
            totalDeletedCount: 2,
            totalFailedCount: 0,
            totalBytesReclaimed: 1_024,
            lastReceiptPath: nil,
            lastHardDelete: false
        )
    }

    @MainActor
    func testBatchClockContextUsesTheSetupFoldersAndStructure() {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)

        XCTAssertNil(appState.batchClockContext, "No folders chosen, no correction")

        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        harness.preferencesStore.folderStructure = .yyyyMM

        let context = appState.batchClockContext
        XCTAssertEqual(context?.sourceRoot, "/tmp/source")
        XCTAssertEqual(context?.destinationRoot, "/tmp/destination")
        XCTAssertEqual(context?.folderStructure, .yyyyMM)
        XCTAssertEqual(context?.namingRules, .chronoframeDefault)
    }

    // AGENTS-INVARIANT: 36
    @MainActor
    func testBatchClockContextUsesTheSourceAndStructureThePreviewWasPlannedWith() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateBatchContext-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = PreviewReviewItem(
            sourcePath: "/watched/trip/IMG_0001.JPG",
            identityRawValue: "1001_digest1",
            resolvedDate: Date(timeIntervalSince1970: 1_718_452_800),
            dateSource: .photoMetadata,
            dateConfidence: .high,
            plannedDestinationPath: nil,
            status: .ready,
            issues: [],
            bucketTimeZoneOffsetSeconds: 0
        )
        let artifact = directory.appendingPathComponent("preview_review_test.jsonl")
        try String(data: JSONEncoder().encode(item), encoding: .utf8)?
            .write(to: artifact, atomically: true, encoding: .utf8)

        let harness = AppStateHarness()
        // Setup points somewhere else: the preview came from a watched-source import.
        harness.setupStore.sourcePath = "/setup-source"
        harness.setupStore.destinationPath = directory.path
        let appState = harness.makeAppState(performInitialBootstrap: false)
        XCTAssertEqual(appState.batchClockContext?.sourceRoot, "/setup-source", "Setup is the fallback")

        await appState.previewReviewStore.load(
            artifactPath: artifact.path,
            destinationRoot: directory.path,
            sourceRoot: "/watched",
            folderStructure: .yyyyMonEvent
        )

        let context = try XCTUnwrap(appState.batchClockContext)
        XCTAssertEqual(context.sourceRoot, "/watched")
        XCTAssertEqual(context.folderStructure, .yyyyMonEvent)
        XCTAssertEqual(
            BatchClockPlanner.choices(forFoldersIn: appState.previewReviewStore.items, sourceRoot: context.sourceRoot)
                .map(\.title),
            ["trip"]
        )
    }

    // AGENTS-INVARIANT: 36
    @MainActor
    func testReviewLoadTakesTheSourceAndStructureFromTheFinishedRunNotSetup() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateReviewLoad-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = PreviewReviewItem(
            sourcePath: "/watched/trip/IMG_0001.JPG",
            identityRawValue: "1001_digest1",
            resolvedDate: Date(timeIntervalSince1970: 1_718_452_800),
            dateSource: .photoMetadata,
            dateConfidence: .high,
            plannedDestinationPath: nil,
            status: .ready,
            issues: [],
            bucketTimeZoneOffsetSeconds: 0
        )
        let artifact = directory.appendingPathComponent("preview_review_test.jsonl")
        try String(data: JSONEncoder().encode(item), encoding: .utf8)?
            .write(to: artifact, atomically: true, encoding: .utf8)

        let harness = AppStateHarness()
        // A watched-source or Photos import plans from its own folder; Setup points elsewhere.
        harness.setupStore.sourcePath = "/setup-source"
        harness.setupStore.destinationPath = directory.path
        harness.preferencesStore.folderStructure = .yyyyMM
        harness.engine.preflightResult = .success(
            RunPreflight(
                configuration: RunConfiguration(
                    mode: .preview,
                    sourcePath: "/watched",
                    destinationPath: directory.path,
                    folderStructure: .yyyyMonEvent
                ),
                resolvedSourcePath: "/watched",
                resolvedDestinationPath: directory.path,
                pendingJobCount: 0
            )
        )
        harness.engine.startMode = .events([
            .complete(
                RunSummary(
                    status: .dryRunFinished,
                    title: "Preview complete",
                    metrics: RunMetrics(plannedCount: 1),
                    artifacts: RunArtifactPaths(
                        destinationRoot: directory.path,
                        previewReviewPath: artifact.path
                    )
                )
            )
        ])
        let appState = harness.makeAppState(performInitialBootstrap: false)

        await appState.startPreview()
        let finished = await waitForCondition { appState.runSessionStore.summary != nil }
        XCTAssertTrue(finished)
        await appState.loadPreviewReviewForCurrentRun()

        let context = try XCTUnwrap(appState.batchClockContext)
        XCTAssertEqual(context.sourceRoot, "/watched", "the run's source, not Setup's")
        XCTAssertEqual(context.folderStructure, .yyyyMonEvent, "the run's structure, not Settings'")
    }

    /// Several chosen folders are staged; the sheet needs the folders, not the
    /// staging folder (chronoframe-planning#113).
    @MainActor
    func testBatchClockContextListsTheFoldersBehindAStagedSource() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateStagedContext-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let folders = ["A", "B"].map { directory.appendingPathComponent($0, isDirectory: true) }
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let stager = DroppedItemStager()
        let staged = try stager.stage(urls: folders).sourceDirectory
        defer {
            stager.cleanup(stagingDirectory: staged)
            try? FileManager.default.removeItem(at: directory)
        }
        let artifact = directory.appendingPathComponent("preview_review_test.jsonl")
        try Data().write(to: artifact)

        let harness = AppStateHarness()
        harness.setupStore.sourcePath = staged.path
        harness.setupStore.destinationPath = directory.path
        harness.engine.preflightResult = .success(
            RunPreflight(
                configuration: RunConfiguration(mode: .preview, sourcePath: staged.path, destinationPath: directory.path),
                resolvedSourcePath: staged.path,
                resolvedDestinationPath: directory.path,
                pendingJobCount: 0
            )
        )
        harness.engine.startMode = .events([
            .complete(
                RunSummary(
                    status: .dryRunFinished,
                    title: "Preview complete",
                    metrics: RunMetrics(plannedCount: 1),
                    artifacts: RunArtifactPaths(
                        destinationRoot: directory.path,
                        previewReviewPath: artifact.path
                    )
                )
            )
        ])
        let appState = harness.makeAppState(performInitialBootstrap: false)

        await appState.startPreview()
        let finished = await waitForCondition { appState.runSessionStore.summary != nil }
        XCTAssertTrue(finished)
        await appState.loadPreviewReviewForCurrentRun()

        XCTAssertEqual(appState.batchClockContext?.sourceFolders, folders.map(\.path))
    }

    // AGENTS-INVARIANT: 36
    @MainActor
    func testStartTransferIsRefusedAfterABatchUntilThePreviewIsRebuilt() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateBatchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let item = PreviewReviewItem(
            sourcePath: "/src/trip/IMG_0001.JPG",
            identityRawValue: "1001_digest1",
            resolvedDate: Date(timeIntervalSince1970: 1_718_452_800),
            dateSource: .photoMetadata,
            dateConfidence: .high,
            plannedDestinationPath: nil,
            status: .ready,
            issues: [],
            bucketTimeZoneOffsetSeconds: 0
        )
        let artifact = directory.appendingPathComponent("preview_review_test.jsonl")
        try String(data: JSONEncoder().encode(item), encoding: .utf8)?
            .write(to: artifact, atomically: true, encoding: .utf8)

        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/src"
        harness.setupStore.destinationPath = directory.path
        let appState = harness.makeAppState(performInitialBootstrap: false)
        let store = appState.previewReviewStore
        await store.load(artifactPath: artifact.path, destinationRoot: directory.path)
        XCTAssertEqual(store.items.count, 1)

        let correction = BatchClockCorrection.shift(seconds: 3_600)
        let preview = BatchClockPlanner.preview(
            items: store.items,
            selection: BatchClockSelection(),
            correction: correction,
            partners: [:],
            context: try XCTUnwrap(appState.batchClockContext)
        )
        let result = await store.applyBatch(preview, correction: correction)
        XCTAssertNotNil(result)
        XCTAssertTrue(store.isStale)

        await appState.startTransfer()

        XCTAssertEqual(
            appState.transientErrorMessage,
            "Rebuild the preview before copying so Chronoframe copies exactly the corrected plan."
        )
        XCTAssertEqual(harness.engine.startConfigurations.count, 0, "No copy starts on a stale preview")

        // Rebuilding the preview clears the stale flag; the guard no longer refuses.
        appState.transientErrorMessage = nil
        await appState.startPreview()
        XCTAssertFalse(store.isStale)
        await appState.startTransfer()
        XCTAssertNotEqual(
            appState.transientErrorMessage,
            "Rebuild the preview before copying so Chronoframe copies exactly the corrected plan."
        )
    }

    @MainActor
    func testOrganizeRunRejectedWhileDeduplicateWorking() async {
        // Finding #7: organize and deduplicate touch the same destination and
        // must not run concurrently.
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/Volumes/Organize"
        harness.deduplicateEngine.holdScanOpen = true
        let appState = harness.makeAppState(performInitialBootstrap: false)

        appState.startDeduplicateScan()
        let working = await waitForCondition { harness.deduplicateSessionStore.isWorking }
        XCTAssertTrue(working)

        await appState.startPreview()

        XCTAssertEqual(harness.engine.startConfigurations.count, 0, "Organize must not start while dedupe is working")
        XCTAssertNotNil(appState.transientErrorMessage)

        harness.deduplicateEngine.finishHeldScan()
    }

    @MainActor
    func testRunSecurityScopeIncludesFolderListBookmarks() async {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/Volumes/Organize"
        harness.engine.startMode = .pending
        for (key, path) in [
            ("manual.source", "/Volumes/A"),
            ("manual.destination", "/Volumes/Organize"),
            ("manual.sourceItem.0", "/Volumes/A"),
            ("manual.sourceItem.1", "/Volumes/B"),
        ] {
            harness.preferencesStore.storeBookmark(FolderBookmark(key: key, path: path, data: Data([1])))
        }
        let appState = harness.makeAppState(performInitialBootstrap: false)
        harness.folderAccessService.scopedAccessRequests.removeAll()

        await appState.startPreview()

        let requests = harness.folderAccessService.scopedAccessRequests
        XCTAssertTrue(
            requests.contains { $0.contains("manual.sourceItem.0") && $0.contains("manual.sourceItem.1") },
            "The run's security scope must cover every folder in the list; got \(requests)"
        )

        appState.cancelRun()
    }

    @MainActor
    func testDeduplicateScanRejectedWhileOrganizeRunning() async {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/Volumes/Organize"
        harness.engine.startMode = .pending
        let appState = harness.makeAppState(performInitialBootstrap: false)

        await appState.startPreview()
        let running = await waitForCondition { appState.runSessionStore.isRunning }
        XCTAssertTrue(running)

        appState.startDeduplicateScan()

        XCTAssertNil(harness.deduplicateEngine.lastScanConfiguration, "Dedupe must not scan while an organize run is active")
        XCTAssertNotNil(appState.transientErrorMessage)

        appState.cancelRun()
    }

    @MainActor
    func testCancelRunOnNASLibraryStopsOnlyTheNASWorkspace() async {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/Volumes/Organize"
        harness.engine.startMode = .pending
        let appState = harness.makeAppState(performInitialBootstrap: false)

        await appState.startPreview()
        let running = await waitForCondition { appState.runSessionStore.isRunning }
        XCTAssertTrue(running)

        appState.selection = .nasLibrary
        appState.cancelRun()

        XCTAssertTrue(appState.runSessionStore.isRunning, "cancelRun on the NAS workspace must not cancel the organize run")
        XCTAssertEqual(appState.nasWorkspaceStore.state, .noLibrary)

        appState.selection = .organize
        appState.cancelRun()
    }

    @MainActor
    func testDeduplicateScanUsesDedicatedFolderWhenSetAndFallsBackOtherwise() {
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = "/Volumes/Organize"
        let appState = harness.makeAppState(performInitialBootstrap: false)

        appState.startDeduplicateScan()
        XCTAssertEqual(harness.deduplicateEngine.lastScanConfiguration?.destinationPath, "/Volumes/Organize")

        harness.preferencesStore.lastDeduplicateDestinationPath = "/Volumes/Dedupe"
        appState.startDeduplicateScan()

        XCTAssertEqual(harness.deduplicateEngine.lastScanConfiguration?.destinationPath, "/Volumes/Dedupe")
    }

    // MARK: - Deduplicate "Scan Folder" card display contract
    //
    // The Deduplicate Scan Folder card shows `deduplicateDestinationPath` and
    // `deduplicateDestinationHelper`, both resolved from three stores in a
    // fallback chain: preferencesStore (dedicated dedupe folder) → setupStore
    // (Organize destination) → historyStore (last organized root). A reactivity
    // bug shipped where the card observed only `appState` and never re-rendered
    // when those stores changed — the resolved value was correct, but stale on
    // screen. These tests pin the two halves the fix depends on: the resolved
    // value/helper tracks every fallback transition, and each source property
    // stays observable so a view bound to it re-renders.
    //
    // That the card itself observes all three stores is not unit-testable here
    // without a SwiftUI view-inspection harness — the check_app_layer_changes
    // guard and code review cover the wiring.

    @MainActor
    func testDeduplicateDestinationPathFollowsFullFallbackChain() {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)

        // Only the last organized root is known.
        harness.historyStore.setDestinationRoot("/Volumes/History")
        XCTAssertEqual(appState.deduplicateDestinationPath, "/Volumes/History")

        // The Organize destination outranks history.
        harness.setupStore.destinationPath = "/Volumes/Organize"
        XCTAssertEqual(appState.deduplicateDestinationPath, "/Volumes/Organize")

        // A dedicated dedupe folder outranks everything.
        harness.preferencesStore.lastDeduplicateDestinationPath = "/Volumes/Dedupe"
        XCTAssertEqual(appState.deduplicateDestinationPath, "/Volumes/Dedupe")

        // Clearing the dedicated folder falls back to the Organize destination.
        harness.preferencesStore.lastDeduplicateDestinationPath = ""
        XCTAssertEqual(appState.deduplicateDestinationPath, "/Volumes/Organize")
    }

    @MainActor
    func testDeduplicateDestinationHelperReflectsEachState() {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)

        // Nothing set anywhere.
        XCTAssertTrue(appState.deduplicateDestinationPath.isEmpty)
        XCTAssertEqual(
            appState.deduplicateDestinationHelper,
            "Choose the folder to scan for duplicate photos."
        )

        // Falling back to the Organize destination.
        harness.setupStore.destinationPath = "/Volumes/Organize"
        XCTAssertFalse(appState.hasDedicatedDeduplicateDestinationPath)
        XCTAssertEqual(
            appState.deduplicateDestinationHelper,
            "Using the Organize destination until you choose a Deduplicate folder."
        )

        // A dedicated dedupe folder is set.
        harness.preferencesStore.lastDeduplicateDestinationPath = "/Volumes/Dedupe"
        XCTAssertTrue(appState.hasDedicatedDeduplicateDestinationPath)
        XCTAssertEqual(
            appState.deduplicateDestinationHelper,
            "Only this folder is scanned for duplicates."
        )
    }

    @MainActor
    func testDeduplicateDestinationSourcesStayObservable() {
        let harness = AppStateHarness()
        _ = harness.makeAppState(performInitialBootstrap: false)

        // The card observes these three stores so it re-renders when the
        // resolved Scan Folder path changes. If any property stops being
        // @Published, a correctly-wired view goes stale — the reactivity
        // regression this guards against.
        assertEmitsObjectWillChange(harness.preferencesStore) {
            harness.preferencesStore.lastDeduplicateDestinationPath = "/Volumes/Dedupe"
        }
        assertEmitsObjectWillChange(harness.setupStore) {
            harness.setupStore.destinationPath = "/Volumes/Organize"
        }
        assertEmitsObjectWillChange(harness.historyStore) {
            harness.historyStore.setDestinationRoot("/Volumes/History")
        }
    }

    private func assertEmitsObjectWillChange<T: ObservableObject>(
        _ object: T,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ mutate: () -> Void
    ) where T.ObjectWillChangePublisher == ObservableObjectPublisher {
        var emitted = false
        let cancellable = object.objectWillChange.sink { _ in emitted = true }
        mutate()
        cancellable.cancel()
        XCTAssertTrue(emitted, "Expected objectWillChange to fire after mutation", file: file, line: line)
    }

    /// AGENTS-INVARIANT: 6
    /// The prominent Deduplicate "Move to Trash" button must commit only the
    /// clusters the user has actually reviewed/approved. Scan completion
    /// preselects a Delete decision for every cluster's non-keeper (including
    /// low/medium-confidence, dHash-only weak matches) so the per-cluster UI
    /// can preview them — but those weak preselects must stay review-only
    /// until explicitly confirmed. Regression: the primary commit used to
    /// route through the full-plan commit path, trashing unreviewed weak
    /// matches and deleting more files than the confirmation dialog (which
    /// shows the reviewed count) stated.
    @MainActor
    func testPrimaryDeduplicateCommitOnlyTrashesReviewedClusters() async throws {
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = "/dest"

        let highCluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [
                PhotoCandidate(path: "/dest/high-keep.jpg", size: 100, modificationTime: 0, qualityScore: 0.9),
                PhotoCandidate(path: "/dest/high-delete.jpg", size: 100, modificationTime: 0, qualityScore: 0.4),
            ],
            suggestedKeeperIDs: ["/dest/high-keep.jpg"],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
        )
        let weakCluster = DuplicateCluster(
            kind: .nearDuplicate,
            members: [
                PhotoCandidate(path: "/dest/weak-keep.jpg", size: 100, modificationTime: 0, qualityScore: 0.9),
                PhotoCandidate(path: "/dest/weak-delete.jpg", size: 100, modificationTime: 0, qualityScore: 0.4),
            ],
            suggestedKeeperIDs: ["/dest/weak-keep.jpg"],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .medium, matchReason: MatchReason(kind: .nearDuplicate))
        )
        harness.deduplicateEngine.clustersToEmit = [highCluster, weakCluster]
        harness.deduplicateEngine.commitEvents = [
            .started(totalToDelete: 1),
            .complete(DeduplicateCommitSummary(
                deletedCount: 1, failedCount: 0, bytesReclaimed: 100,
                receiptPath: nil, hardDelete: false
            )),
        ]

        let appState = harness.makeAppState(performInitialBootstrap: false)
        appState.startDeduplicateScan()
        let scanned = await waitForCondition { harness.deduplicateSessionStore.status == .readyToReview }
        XCTAssertTrue(scanned)

        // User approves only the high-confidence cluster; the weak cluster is
        // left unreviewed (its non-keeper sits at a scan-time Delete preselect).
        harness.deduplicateSessionStore.acceptSuggestionsForCluster(highCluster)
        XCTAssertTrue(harness.deduplicateSessionStore.approvedClusterIDs.contains(highCluster.id))
        XCTAssertFalse(harness.deduplicateSessionStore.approvedClusterIDs.contains(weakCluster.id))

        appState.commitDeduplicateDecisions()
        let committed = await waitForCondition { harness.deduplicateSessionStore.status == .completed }
        XCTAssertTrue(committed)

        // The executor must only ever see the reviewed cluster.
        let committedPlan = try XCTUnwrap(harness.deduplicateEngine.lastCommitPlan)
        let committedClusterIDs = Set(committedPlan.items.map(\.owningClusterID))
        XCTAssertEqual(committedClusterIDs, [highCluster.id],
            "Primary commit must scope the executor to reviewed clusters only.")

        let pathsToDelete = Set(committedPlan.pathsToDelete)
        XCTAssertTrue(pathsToDelete.contains("/dest/high-delete.jpg"),
            "Reviewed high-confidence non-keeper should be trashed.")
        XCTAssertFalse(pathsToDelete.contains("/dest/weak-delete.jpg"),
            "Unreviewed weak-match non-keeper must NOT be trashed.")
    }

    @MainActor
    func testFacadeForwardsPreviewAndTransferFlows() async {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        harness.engine.startMode = .events([
            .complete(
                RunSummary(
                    status: .dryRunFinished,
                    title: "Preview complete",
                    metrics: RunMetrics(plannedCount: 1),
                    artifacts: RunArtifactPaths(
                        destinationRoot: "/tmp/destination",
                        reportPath: "/tmp/destination/.organize_logs/dry_run_report.csv",
                        logFilePath: "/tmp/destination/.organize_log.txt",
                        logsDirectoryPath: "/tmp/destination/.organize_logs"
                    )
                )
            )
        ])
        let appState = harness.makeAppState()
        appState.setupStore.sourcePath = "/tmp/source"
        appState.setupStore.destinationPath = "/tmp/destination"

        await appState.startPreview()
        let finished = await waitForCondition { appState.runSessionStore.summary != nil }

        XCTAssertTrue(finished)
        XCTAssertEqual(appState.selection, .organize)
        XCTAssertEqual(appState.organizeSubSelection, .run)
        XCTAssertEqual(harness.engine.startConfigurations.count, 1)
        harness.engine.preflightResult = .success(
            RunPreflight(
                configuration: RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: "/tmp/destination"),
                resolvedSourcePath: "/tmp/source",
                resolvedDestinationPath: "/tmp/destination",
                pendingJobCount: 2
            )
        )
        harness.engine.resumeMode = .events([
            .complete(
                RunSummary(
                    status: .finished,
                    title: "Transfer complete",
                    metrics: RunMetrics(copiedCount: 3),
                    artifacts: RunArtifactPaths(destinationRoot: "/tmp/destination")
                )
            )
        ])

        await appState.startTransfer()

        XCTAssertEqual(appState.selection, .organize)
        XCTAssertEqual(appState.organizeSubSelection, .run)
        XCTAssertEqual(appState.runSessionStore.prompt?.kind, .resumePendingJobs)

        appState.confirmRunPrompt()
        let transferFinished = await waitForCondition { appState.runSessionStore.summary?.status == .finished }

        XCTAssertTrue(transferFinished)
        XCTAssertEqual(harness.engine.resumeConfigurations.count, 1)
    }

    @MainActor
    func testFacadeRoutesProfileAndHistoryActionsAcrossCollaborators() async throws {
        let harness = AppStateHarness()
        let card = FileManager.default.temporaryDirectory
            .appendingPathComponent("Card-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: card) }
        harness.repository.profiles = [
            Profile(name: "travel", sourcePath: card.path, destinationPath: "/Volumes/Trips")
        ]
        harness.preferencesStore.storeBookmark(FolderBookmark(key: "manual.source", path: card.path, data: Data([0x01])))
        harness.preferencesStore.storeBookmark(FolderBookmark(key: "manual.destination", path: "/Volumes/Trips", data: Data([0x02])))
        let appState = harness.makeAppState()

        appState.refreshProfiles()
        appState.useProfile(named: "travel")
        appState.setupStore.newProfileName = "archive"
        appState.saveCurrentPathsAsProfile()

        let record = TransferredSourceRecord(
            sourcePath: card.path,
            firstTransferredAt: Date(),
            lastTransferredAt: Date(),
            runCount: 1,
            lastCopiedCount: 10,
            totalCopiedCount: 10
        )
        await appState.useHistoricalSource(record)

        XCTAssertEqual(appState.selection, .organize)
        XCTAssertEqual(appState.organizeSubSelection, .setup)
        XCTAssertEqual(appState.setupStore.selectedProfileName, "")
        XCTAssertEqual(appState.setupStore.sourcePath, card.path)
        XCTAssertEqual(harness.repository.savedProfiles.last?.name, "archive")
    }

    @MainActor
    func testWillTerminateFlushesDedupeReviewSave() async {
        let harness = AppStateHarness()
        let first = PhotoCandidate(path: "/dest/a.jpg", size: 100, modificationTime: 0)
        let second = PhotoCandidate(path: "/dest/b.jpg", size: 100, modificationTime: 0)
        harness.deduplicateEngine.clustersToEmit = [
            DuplicateCluster(
                kind: .exactDuplicate,
                members: [first, second],
                suggestedKeeperIDs: [first.path],
                bytesIfPruned: 100
            )
        ]
        let snapshotStore = RecordingDedupeSnapshotStore()
        let store = DeduplicateSessionStore(
            engine: harness.deduplicateEngine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: harness.defaults),
            reviewSnapshotStore: snapshotStore,
            saveDebounceNanoseconds: 60_000_000_000
        )
        let appState = AppState(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            runLogStore: harness.runLogStore,
            historyStore: harness.historyStore,
            runSessionStore: harness.runSessionStore,
            deduplicateSessionStore: store,
            guardianStore: harness.makeGuardianStore(),
            verifyStore: harness.makeVerifyStore(),
            folderAccessService: harness.folderAccessService,
            finderService: harness.finderService,
            profilesRepository: harness.repository,
            performInitialBootstrap: false,
            volumeClassifier: AppStateHarness.localClassifier,
            showSettingsWindowAction: {}
        )

        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        store.setDecision(.keep, forPath: second.path)
        XCTAssertEqual(snapshotStore.saveCount, 0, "The debounce has not elapsed yet.")

        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: NSApp)

        XCTAssertEqual(snapshotStore.saveCount, 1)
        withExtendedLifetime(appState) {}
    }

    // MARK: - Photos import resume (C-07)

    /// Writes a stopped checkpoint whose completed files are intact.
    @discardableResult
    private func seedStoppedCheckpoint(
        in parent: URL,
        assetIDs: [String],
        destinationPath: String
    ) throws -> URL {
        let dir = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var checkpoint = PhotosImportCheckpoint(
            importID: UUID(),
            createdAt: date,
            destinationPath: destinationPath,
            destinationBookmarkKeys: ["manual.destination"],
            plan: PhotosExportPlan(entries: assetIDs.map {
                PhotosAssetExportEntry(assetID: $0, mediaKind: .photo, stagingStem: $0)
            })
        )
        for id in assetIDs {
            let data = Data("bytes-\(id)".utf8)
            let fileURL = dir.appendingPathComponent("\(id).jpg")
            try data.write(to: fileURL)
            checkpoint.recordCompleted(
                PhotosCompletedAssetRecord(
                    assetID: id,
                    files: [PhotosExportedFile(assetID: id, stagingStem: id, path: fileURL.path)],
                    sourceDateHints: [
                        SourceDateHint.pathKey(for: fileURL.path): SourceDateHint(
                            identity: FileIdentity(size: Int64(data.count), digest: "digest-\(id)"),
                            resolvedDate: .unknown
                        )
                    ]
                ),
                at: date
            )
        }
        checkpoint.setState(.stopped, at: date)
        try PhotosImportFileCheckpointStore().save(checkpoint, in: dir)
        return dir
    }

    @MainActor
    private func pendingPhotosPreview(_ harness: AppStateHarness) async throws -> (AppState, URL) {
        // It has to exist: staging is kept while its destination can't be checked.
        let destination = try makeTemporaryFolder("PhotosDestination").path
        harness.setupStore.destinationPath = destination
        let staging = try seedStoppedCheckpoint(in: harness.photosStagingParent, assetIDs: ["a"], destinationPath: destination)
        let state = harness.makeAppState(performInitialBootstrap: false, restoreBookmarksDuringBootstrap: false)
        state.photosImportStore.refreshResumableImport(destination: state.currentDestinationCapture())
        await state.resumeInterruptedPhotosImport()
        let ready = await waitForCondition { harness.runSessionStore.status == .dryRunFinished }
        XCTAssertTrue(ready && state.hasActivePhotosImport)
        return (state, staging)
    }

    // AGENTS-INVARIANT: 22
    @MainActor
    func testRebuildPreviewKeepsPhotosStagingAndHintsWithoutSetupSource() async throws {
        let harness = AppStateHarness()
        let (state, staging) = try await pendingPhotosPreview(harness)
        let original = try XCTUnwrap(harness.engine.preflightConfigurations.last)
        state.previewReviewStore.markStale()

        await state.startPreview()

        XCTAssertEqual(harness.engine.preflightConfigurations.count, 2)
        XCTAssertEqual(harness.engine.preflightConfigurations.last, original)
        XCTAssertTrue(state.hasActivePhotosImport)
        XCTAssertEqual(try Data(contentsOf: staging.appendingPathComponent("a.jpg")), Data("bytes-a".utf8))
    }

    @MainActor
    func testExplicitSetupPreviewReplacesPendingPhotosImport() async throws {
        let harness = AppStateHarness()
        let source = try makeTemporaryFolder("Setup")
        harness.setupStore.sourcePath = source.path
        let (state, staging) = try await pendingPhotosPreview(harness)

        await state.startPreview(fromSetup: true)

        XCTAssertEqual(harness.engine.preflightConfigurations.last?.sourcePath, source.path)
        XCTAssertFalse(state.hasActivePhotosImport)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
    }

    @MainActor
    func testSetupSourceChangeRetiresPhotosPreviewButCancellingPickerKeepsIt() async throws {
        let harness = AppStateHarness()
        let (state, staging) = try await pendingPhotosPreview(harness)
        await state.chooseSourceFolder()
        XCTAssertTrue(state.hasActivePhotosImport)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.path))

        let source = try makeTemporaryFolder("Setup")
        await state.selectSourceFolder(source)
        XCTAssertFalse(state.hasActivePhotosImport)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        XCTAssertEqual(harness.runSessionStore.status, .idle)
    }

    @MainActor
    private func pendingWatchedPreview(_ harness: AppStateHarness, sourceURL: URL) async throws -> AppState {
        let store = WatchedSourcesStore()
        let source = WatchedSource(path: sourceURL.path, label: "watched")
        store.insert(source)
        store.setAvailability(id: source.id, .available)
        harness.preferencesStore.storeBookmark(FolderBookmark(
            key: SourceWatchCoordinator.bookmarkKey(for: source.id), path: sourceURL.path, data: Data(sourceURL.path.utf8)
        ))
        harness.setupStore.destinationPath = sourceURL.deletingLastPathComponent().appendingPathComponent("library").path
        let state = harness.makeAppState(watchedSourcesStore: store, performInitialBootstrap: false)
        await state.reviewAndImportWatchedSource(id: source.id)
        let ready = await waitForCondition { harness.runSessionStore.status == .dryRunFinished }
        XCTAssertTrue(ready && state.hasActiveWatchedImport)
        // The preview gives up its folder access once History has loaded, just after it finishes.
        let released = await waitForCondition { harness.folderAccessService.openScopedAccessKeys.isEmpty }
        XCTAssertTrue(released, "A finished preview holds no folder access")
        return state
    }

    @MainActor
    func testRebuildPreviewKeepsWatchedImportInsteadOfSwitchingToSetup() async throws {
        let harness = AppStateHarness()
        let source = try makeTemporaryFolder("Watched")
        harness.setupStore.sourcePath = "/tmp/different-source"
        let state = try await pendingWatchedPreview(harness, sourceURL: source)
        let original = try XCTUnwrap(harness.engine.preflightConfigurations.last)
        await state.startPreview()
        XCTAssertEqual(harness.engine.preflightConfigurations.count, 2)
        XCTAssertEqual(harness.engine.preflightConfigurations.last, original)
        XCTAssertTrue(state.hasActiveWatchedImport)
        let finished = await waitForCondition { harness.runSessionStore.status == .dryRunFinished }
        XCTAssertTrue(finished)
        await state.chooseSourceFolder()
        XCTAssertTrue(state.hasActiveWatchedImport, "Cancelling the picker does not change Setup")
    }

    @MainActor
    func testResumeInterruptedPhotosImportStartsPreviewWithRestoredContext() async throws {
        let harness = AppStateHarness()
        let staging = harness.photosStagingParent
        let destination = "/tmp/appstate-photos-dest"
        harness.setupStore.destinationPath = destination
        let seeded = try seedStoppedCheckpoint(in: staging, assetIDs: ["a", "b"], destinationPath: destination)
        let appState = harness.makeAppState(performInitialBootstrap: false, restoreBookmarksDuringBootstrap: false)
        appState.photosImportStore.refreshResumableImport(
            destination: appState.currentDestinationCapture()
        )
        XCTAssertNotNil(appState.photosImportStore.resumable)

        await appState.resumeInterruptedPhotosImport()

        // `runCoordinator` is private, so the restored context is observed
        // through the preview run it pinned: the staging directory it resumed
        // and the date hints of exactly the checkpoint's exported assets.
        XCTAssertTrue(appState.hasActivePhotosImport)
        XCTAssertNil(appState.transientErrorMessage)
        let requested = try XCTUnwrap(harness.engine.preflightConfigurations.last)
        XCTAssertEqual(requested.mode, .preview)
        XCTAssertEqual(
            URL(fileURLWithPath: requested.sourcePath).resolvingSymlinksInPath().path,
            seeded.resolvingSymlinksInPath().path
        )
        XCTAssertEqual(requested.destinationPath, destination)
        XCTAssertEqual(
            Set(requested.sourceDateHints.keys),
            Set(["a", "b"].map { SourceDateHint.pathKey(for: seeded.appendingPathComponent("\($0).jpg").path) })
        )
    }

    @MainActor
    func testResumeRefusedCopiesStatusToTransientError() async throws {
        let harness = AppStateHarness()
        let staging = harness.photosStagingParent
        harness.setupStore.destinationPath = "/tmp/appstate-photos-other-dest"
        try seedStoppedCheckpoint(in: staging, assetIDs: ["a"], destinationPath: "/tmp/appstate-photos-dest")
        let appState = harness.makeAppState(performInitialBootstrap: false, restoreBookmarksDuringBootstrap: false)
        // Offered with no destination known, as before the user chose one.
        appState.photosImportStore.refreshResumableImport(destination: nil)
        XCTAssertNotNil(appState.photosImportStore.resumable)

        await appState.resumeInterruptedPhotosImport()

        let status = try XCTUnwrap(appState.photosImportStore.statusMessage)
        XCTAssertEqual(appState.transientErrorMessage, status)
        XCTAssertFalse(appState.hasActivePhotosImport)
        XCTAssertTrue(harness.engine.preflightConfigurations.isEmpty, "A refused resume starts no run")
    }

    @MainActor
    func testLaunchRefreshesResumableImport() throws {
        let harness = AppStateHarness()
        let staging = harness.photosStagingParent
        let destination = "/tmp/appstate-photos-dest"
        harness.setupStore.destinationPath = destination
        try seedStoppedCheckpoint(in: staging, assetIDs: ["a", "b"], destinationPath: destination)

        let appState = harness.makeAppState(performInitialBootstrap: true, restoreBookmarksDuringBootstrap: false)

        let resumable = try XCTUnwrap(appState.photosImportStore.resumable)
        XCTAssertEqual(resumable.readyCount, 2)
        XCTAssertEqual(resumable.totalCount, 2)
    }

    #if DEBUG
    @MainActor
    func testDebugStagingOverrideIsHonoured() {
        let override = FileManager.default.temporaryDirectory
            .appendingPathComponent("appstate-photos-override-\(UUID().uuidString)", isDirectory: true)

        let overridden = AppState.photosStagingParentURL(
            environment: ["CHRONOFRAME_PHOTOS_STAGING_DIR": override.path]
        )
        let defaulted = AppState.photosStagingParentURL(environment: [:])

        XCTAssertEqual(overridden.standardizedFileURL.path, override.standardizedFileURL.path)
        XCTAssertNotEqual(defaulted.standardizedFileURL.path, override.standardizedFileURL.path)
        XCTAssertEqual(defaulted.lastPathComponent, "photos_import_staging")
    }
    #endif

    /// An actual folder list edit replaces the pending import.
    @MainActor
    func testAddAndRemoveSourceItemsInvalidateWatchedImport() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("appstate-source-items-\(UUID().uuidString)", isDirectory: true)
        let watched = root.appendingPathComponent("watched", isDirectory: true)
        let listed = root.appendingPathComponent("listed", isDirectory: true)
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: listed, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let harness = AppStateHarness()
        let store = WatchedSourcesStore()
        let source = WatchedSource(path: watched.path, label: "watched")
        store.insert(source)
        store.setAvailability(id: source.id, .available)
        harness.preferencesStore.storeBookmark(
            FolderBookmark(
                key: SourceWatchCoordinator.bookmarkKey(for: source.id),
                path: watched.path,
                data: Data(watched.path.utf8)
            )
        )
        harness.setupStore.destinationPath = root.appendingPathComponent("library").path
        let appState = harness.makeAppState(watchedSourcesStore: store, performInitialBootstrap: false)

        await appState.reviewAndImportWatchedSource(id: source.id)
        let firstFinished = await waitForCondition { !harness.runSessionStore.isRunning }
        XCTAssertTrue(firstFinished)
        XCTAssertTrue(appState.hasActiveWatchedImport, "Setup for the test: an import is pending")

        await appState.addSourceItems([listed])
        XCTAssertFalse(appState.hasActiveWatchedImport, "Adding a folder drops the pending import")

        await appState.reviewAndImportWatchedSource(id: source.id)
        let secondFinished = await waitForCondition { !harness.runSessionStore.isRunning }
        XCTAssertTrue(secondFinished)
        XCTAssertTrue(appState.hasActiveWatchedImport, "Setup for the test: an import is pending again")

        await appState.removeSourceItem(listed)
        XCTAssertFalse(appState.hasActiveWatchedImport, "Removing a folder drops the pending import")
    }

    // MARK: - Free limit on the preview (FRX C-07)

    /// An App Store-channel state with nothing used from the organize allowance,
    /// built on the harness's stores so its mock engine records what is asked.
    @MainActor
    private func makeMeteredState(
        harness: AppStateHarness,
        organizeUsed: Int = 0,
        deduplicateSessionStore: DeduplicateSessionStore? = nil
    ) -> AppState {
        let accountKey = "frx-wp04-account"
        let ledger = InMemoryTrialLedger()
        if organizeUsed > 0 {
            _ = try? ledger.reserve(
                runID: UUID(), accountKey: accountKey, meter: .organize,
                count: organizeUsed, destinationRoot: "/tmp/destination"
            )
        }
        let trialStore = TrialStatusStore(ledger: ledger)
        trialStore.refresh(entitlement: .locked, accountKey: accountKey)
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        return AppState(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            runLogStore: harness.runLogStore,
            historyStore: harness.historyStore,
            runSessionStore: harness.runSessionStore,
            deduplicateSessionStore: deduplicateSessionStore ?? harness.deduplicateSessionStore,
            photosImportStore: PhotosImportStore(
                access: AppStatePhotosAccessStub(),
                catalog: AppStatePhotosCatalogStub(),
                exporter: AppStatePhotosExporterStub(),
                stagingParentURL: harness.photosStagingParent
            ),
            guardianStore: harness.makeGuardianStore(),
            verifyStore: harness.makeVerifyStore(),
            folderAccessService: harness.folderAccessService,
            finderService: harness.finderService,
            profilesRepository: harness.repository,
            performInitialBootstrap: false,
            restoreBookmarksDuringBootstrap: false,
            trialStatusStore: trialStore,
            isAppStoreChannel: true,
            volumeClassifier: AppStateHarness.localClassifier
        )
    }

    @MainActor
    func testStartFreeMonthCopyRequestsAProposalForThatMonth() async throws {
        let harness = AppStateHarness()
        let state = makeMeteredState(harness: harness, organizeUsed: 120)
        let options = FreeMonthBatchPlanner.options(newFilesByMonth: ["2026-10": 212, "2026-09": 148], remaining: 380)
        let september = try XCTUnwrap(options.first { $0.key == "2026-09" })

        await state.startFreeMonthCopy(september)
        let started = await waitForCondition { harness.engine.startBatches.count == 1 }

        XCTAssertTrue(started)
        XCTAssertEqual(harness.engine.startBatches.count, 1)
        let batch = try XCTUnwrap(harness.engine.startBatches.first)
        XCTAssertEqual(batch.monthRequest, FreeMonthRequest(key: "2026-09", limit: 380))
        XCTAssertTrue(batch.isEmpty, "A request confirms no file; the sheet that follows lists them")
        XCTAssertEqual(harness.engine.startConfigurations.count, 1)
    }

    /// FRX H-FRX-2: pressing Not Now on the free-month sheet changes nothing, so
    /// the ready preview (and the free-copy offer built from it) is still there.
    @MainActor
    func testNotNowOnTheFreeMonthSheetKeepsTheReadyPreview() async throws {
        let harness = AppStateHarness()
        let state = makeMeteredState(harness: harness, organizeUsed: 120)
        let summary = RunSummary(
            status: .dryRunFinished,
            title: "Preview complete",
            metrics: RunMetrics(plannedCount: 18_412, newFilesByMonth: ["2026-10": 212, "2026-09": 148]),
            artifacts: RunArtifactPaths(destinationRoot: "/tmp/destination")
        )
        harness.engine.startMode = .events([.complete(summary)])
        await state.startPreview()
        let previewed = await waitForCondition { harness.runSessionStore.summary?.status == .dryRunFinished }
        XCTAssertTrue(previewed)
        let options = FreeMonthBatchPlanner.options(newFilesByMonth: ["2026-10": 212, "2026-09": 148], remaining: 380)
        let september = try XCTUnwrap(options.first { $0.key == "2026-09" })

        harness.engine.startMode = .fails(TrialAuthorizationError(
            refusal: .allowanceSpent(TrialRefusal(meter: .organize, requested: 18_412, remaining: 380)),
            offeredBatch: FreeTestBatch(included: [], deferredCount: 0, monthKey: "2026-09", wasRequested: true)
        ))
        await state.startFreeMonthCopy(september)
        let refused = await waitForCondition { state.unlockRefusal != nil }
        XCTAssertTrue(refused)
        XCTAssertEqual(harness.runSessionStore.status, .idle)

        state.dismissUnlockSheet()

        XCTAssertNil(state.unlockRefusal)
        XCTAssertEqual(harness.runSessionStore.status, .dryRunFinished)
        XCTAssertEqual(harness.runSessionStore.summary, summary)
        XCTAssertEqual(harness.runSessionStore.metrics.plannedCount, 18_412)
        XCTAssertEqual(harness.runSessionStore.metrics.newFilesByMonth, ["2026-10": 212, "2026-09": 148])
    }

    @MainActor
    func testOverAllowanceScenarioPreviewMatchesTheFixtureContract() async throws {
        let appState = UITestAppStateFactory.make(scenario: .runPreviewOverAllowance)
        let finished = await waitForCondition(timeoutNanoseconds: 2_000_000_000) {
            appState.runSessionStore.summary?.status == .dryRunFinished
        }
        XCTAssertTrue(finished)
        let metrics = try XCTUnwrap(appState.runSessionStore.summary?.metrics)
        XCTAssertEqual(metrics.discoveredCount, 18_475)
        XCTAssertEqual(metrics.plannedCount, 18_412)
        XCTAssertEqual(metrics.alreadyInDestinationCount, 63)
        XCTAssertEqual(metrics.duplicateCount, 1_204)
        XCTAssertEqual(metrics.newFilesByMonth["2026-10"], 212)
        XCTAssertEqual(metrics.newFilesByMonth["2026-09"], 148)
        XCTAssertEqual(metrics.newFilesByMonth["2026-08"], 734)
        XCTAssertGreaterThanOrEqual(metrics.dateHistogram.count, 14)
        XCTAssertEqual(metrics.dateHistogram.last?.key, "2026-10")
        XCTAssertTrue(appState.isAppStoreChannel)
        await appState.refreshTrialStatus()
        XCTAssertEqual(appState.organizeAllowanceRemaining, 500)
    }

    /// #305: the Timeline header, the selected month and the free-month card all
    /// read from one set of numbers, so they cannot disagree about the plan.
    @MainActor
    func testOverAllowanceFixtureIsInternallyConsistent() async throws {
        let appState = UITestAppStateFactory.make(scenario: .runPreviewOverAllowance)
        let finished = await waitForCondition(timeoutNanoseconds: 2_000_000_000) {
            appState.runSessionStore.summary?.status == .dryRunFinished
        }
        XCTAssertTrue(finished)
        let metrics = try XCTUnwrap(appState.runSessionStore.summary?.metrics)

        // The Timeline header sums the histogram: it must be the plan.
        XCTAssertEqual(metrics.dateHistogram.reduce(0) { $0 + $1.plannedCount }, metrics.plannedCount)
        // New files by month are the plan minus its extra copies.
        XCTAssertEqual(
            metrics.newFilesByMonth.values.reduce(0, +),
            metrics.plannedCount - metrics.duplicateCount
        )
        // Found = plan + already there.
        XCTAssertEqual(metrics.discoveredCount, metrics.plannedCount + metrics.alreadyInDestinationCount)

        // A month's new files can never exceed the month's bar, and every month
        // with a bar has new files listed (a month can be all new).
        let barsByMonth = Dictionary(uniqueKeysWithValues: metrics.dateHistogram.map { ($0.key, $0.plannedCount) })
        XCTAssertEqual(Set(metrics.newFilesByMonth.keys), Set(barsByMonth.keys))
        for (key, newFiles) in metrics.newFilesByMonth {
            let bar = try XCTUnwrap(barsByMonth[key], key)
            XCTAssertLessThanOrEqual(newFiles, bar, key)
        }

        // The newest month is selected on arrival, and the card offers that same
        // number: no extra copies fall in it.
        let newest = try XCTUnwrap(metrics.dateHistogram.last)
        XCTAssertEqual(newest.plannedCount, metrics.newFilesByMonth[newest.key])
        XCTAssertEqual(newest.plannedCount, 212)
        let options = FreeMonthBatchPlanner.options(newFilesByMonth: metrics.newFilesByMonth, remaining: 500)
        XCTAssertEqual(options.first?.key, newest.key)
        XCTAssertEqual(options.first?.fileCount, newest.plannedCount)
    }

    @MainActor
    func testStartFreeMonthCopyDoesNothingWithoutAKnownAllowance() async throws {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        // The default test channel is not the App Store build: nothing is metered.
        let state = harness.makeAppState(performInitialBootstrap: false)
        let option = try XCTUnwrap(
            FreeMonthBatchPlanner.options(newFilesByMonth: ["2026-10": 10], remaining: 500).first
        )

        await state.startFreeMonthCopy(option)

        XCTAssertTrue(harness.engine.startBatches.isEmpty)
        XCTAssertTrue(harness.engine.startConfigurations.isEmpty)
        state.requestUnlockForPlan(requested: 600)
        XCTAssertNil(state.requestedUnlockRefusal)
        XCTAssertNil(state.unlockRefusal)
    }

    @MainActor
    func testRequestUnlockForPlanPresentsOrganizeRefusal() async {
        let harness = AppStateHarness()
        let state = makeMeteredState(harness: harness, organizeUsed: 120)
        harness.engine.startMode = .events([
            .complete(RunSummary(
                status: .dryRunFinished,
                title: "Preview complete",
                metrics: RunMetrics(plannedCount: 18_412),
                artifacts: RunArtifactPaths(destinationRoot: "/tmp/destination")
            ))
        ])
        await state.startPreview()
        let previewed = await waitForCondition { harness.runSessionStore.summary?.status == .dryRunFinished }
        XCTAssertTrue(previewed)
        XCTAssertNil(state.unlockRefusal)

        state.requestUnlockForPlan()

        let expected = TrialAuthorizationRefusal.allowanceSpent(
            TrialRefusal(meter: .organize, requested: 18_412, remaining: 380)
        )
        XCTAssertEqual(state.requestedUnlockRefusal, expected)
        XCTAssertEqual(state.unlockRefusal, expected)

        state.requestUnlockForPlan(requested: 77)
        XCTAssertEqual(
            state.unlockRefusal,
            .allowanceSpent(TrialRefusal(meter: .organize, requested: 77, remaining: 380))
        )
    }

    /// CR #307: the sheet copy depends on whether a run was refused or the person asked.
    @MainActor
    func testRequestedUnlockIsMarkedRequestedAndClearsOnDismiss() {
        let harness = AppStateHarness()
        let state = makeMeteredState(harness: harness, organizeUsed: 120)
        XCTAssertFalse(state.unlockWasRequested)

        state.requestUnlockForPlan(requested: 600)
        XCTAssertTrue(state.unlockWasRequested)

        state.dismissUnlockSheet()
        XCTAssertFalse(state.unlockWasRequested)
    }

    /// CR #307: the finished-copy card has no Start Copying, so after the purchase the
    /// person is led to a fresh preview, and nothing is copied until they confirm.
    @MainActor
    func testUnlockRequestedFromFinishedRunStartsAFreshPreviewAfterPurchase() async {
        let harness = AppStateHarness()
        let state = makeMeteredState(harness: harness, organizeUsed: 500)
        harness.engine.startMode = .events([
            .complete(RunSummary(
                status: .dryRunFinished,
                title: "Preview complete",
                metrics: RunMetrics(plannedCount: 6_000),
                artifacts: RunArtifactPaths(destinationRoot: "/tmp/destination")
            ))
        ])

        // A finished Setup transfer is what the finished-copy card follows; the
        // follow-up preview goes back to where that copy came from.
        harness.engine.preflightResult = .success(RunPreflight(
            configuration: RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: "/tmp/destination"),
            resolvedSourcePath: "/tmp/source",
            resolvedDestinationPath: "/tmp/destination"
        ))
        harness.engine.startMode = .events([
            .complete(RunSummary(
                status: .finished,
                title: "Transfer complete",
                metrics: RunMetrics(copiedCount: 1),
                artifacts: RunArtifactPaths(destinationRoot: "/tmp/destination")
            ))
        ])
        await state.startTransfer()
        state.confirmRunPrompt()
        let transferred = await waitForCondition { harness.runSessionStore.summary?.status == .finished }
        XCTAssertTrue(transferred)
        harness.engine.preflightResult = .success(RunPreflight(
            configuration: RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: "/tmp/destination"),
            resolvedSourcePath: "/tmp/source",
            resolvedDestinationPath: "/tmp/destination"
        ))
        harness.engine.startMode = .events([
            .complete(RunSummary(
                status: .dryRunFinished,
                title: "Preview complete",
                metrics: RunMetrics(plannedCount: 6_000),
                artifacts: RunArtifactPaths(destinationRoot: "/tmp/destination")
            ))
        ])
        let startsBefore = harness.engine.startConfigurations.count

        state.requestUnlockForPlan(requested: 6_000, fromFinishedRun: true)
        await state.retryAfterUnlock()

        XCTAssertNil(state.requestedUnlockRefusal)
        let previewed = await waitForCondition { harness.runSessionStore.summary?.status == .dryRunFinished }
        XCTAssertTrue(previewed)
        XCTAssertEqual(
            harness.engine.startConfigurations.dropFirst(startsBefore).map(\.mode), [.preview],
            "copying must wait for the person"
        )
    }

    /// BCL review: the fresh preview after an unlock plans from the destination's
    /// override table, so it must wait for a camera-clock write still in the queue (INV-36).
    // AGENTS-INVARIANT: 36
    @MainActor
    func testUnlockFromFinishedRunWaitsForQueuedBatchWritesBeforePlanning() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateUnlockBatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = PreviewReviewItem(
            sourcePath: "/tmp/source/trip/IMG_0001.JPG",
            identityRawValue: "1001_digest1",
            resolvedDate: Date(timeIntervalSince1970: 1_718_452_800),
            dateSource: .photoMetadata,
            dateConfidence: .high,
            plannedDestinationPath: nil,
            status: .ready,
            issues: [],
            bucketTimeZoneOffsetSeconds: 0
        )
        let artifact = directory.appendingPathComponent("preview_review_test.jsonl")
        try String(data: JSONEncoder().encode(item), encoding: .utf8)?
            .write(to: artifact, atomically: true, encoding: .utf8)

        let harness = AppStateHarness()
        let state = makeMeteredState(harness: harness, organizeUsed: 500)
        harness.engine.preflightResult = .success(RunPreflight(
            configuration: RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: "/tmp/destination"),
            resolvedSourcePath: "/tmp/source",
            resolvedDestinationPath: "/tmp/destination"
        ))
        harness.engine.startMode = .events([
            .complete(RunSummary(
                status: .finished,
                title: "Transfer complete",
                metrics: RunMetrics(copiedCount: 1),
                artifacts: RunArtifactPaths(destinationRoot: "/tmp/destination")
            ))
        ])
        await state.startTransfer()
        state.confirmRunPrompt()
        let transferred = await waitForCondition { harness.runSessionStore.summary?.status == .finished }
        XCTAssertTrue(transferred)

        let store = state.previewReviewStore
        await store.load(artifactPath: artifact.path, destinationRoot: directory.path)
        let correction = BatchClockCorrection.shift(seconds: 3_600)
        let batchPreview = BatchClockPlanner.preview(
            items: store.items,
            selection: BatchClockSelection(),
            correction: correction,
            partners: [:],
            context: BatchClockContext(sourceRoot: "/tmp/source", destinationRoot: directory.path, folderStructure: .yyyyMMDD)
        )
        // The batch write is queued but has not finished when the unlock completes.
        let applying = Task { await store.applyBatch(batchPreview, correction: correction) }
        await Task.yield()
        XCTAssertTrue(store.isBatchWorkPending)

        // The preview is cleared (destination root goes nil) only once no write is queued.
        var pendingWhenCleared: [Bool] = []
        let cancellable = store.$destinationRoot.dropFirst().sink { root in
            if root == nil { pendingWhenCleared.append(store.isBatchWorkPending) }
        }
        defer { cancellable.cancel() }
        harness.engine.preflightResult = .success(RunPreflight(
            configuration: RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: "/tmp/destination"),
            resolvedSourcePath: "/tmp/source",
            resolvedDestinationPath: "/tmp/destination"
        ))
        harness.engine.startMode = .events([
            .complete(RunSummary(
                status: .dryRunFinished,
                title: "Preview complete",
                metrics: RunMetrics(plannedCount: 1),
                artifacts: RunArtifactPaths(destinationRoot: "/tmp/destination")
            ))
        ])

        state.requestUnlockForPlan(requested: 1, fromFinishedRun: true)
        await state.retryAfterUnlock()
        _ = await applying.value

        XCTAssertEqual(pendingWhenCleared, [false], "a new preview must not be planned before the queued write landed")
    }

    // AGENTS-INVARIANT: 36
    @MainActor
    func testBatchClockSourceAccessFollowsThePreviewsSourceNotSetup() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateBatchScope-\(UUID().uuidString)", isDirectory: true)
        let readableSource = directory.appendingPathComponent("card", isDirectory: true)
        try FileManager.default.createDirectory(at: readableSource, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = PreviewReviewItem(
            sourcePath: "/Volumes/Card/DCIM/IMG_0001.JPG",
            identityRawValue: "1001_digest1",
            resolvedDate: Date(timeIntervalSince1970: 1_718_452_800),
            dateSource: .photoMetadata,
            dateConfidence: .high,
            plannedDestinationPath: nil,
            status: .ready,
            issues: [],
            bucketTimeZoneOffsetSeconds: 0
        )
        let artifact = directory.appendingPathComponent("preview_review_test.jsonl")
        try String(data: JSONEncoder().encode(item), encoding: .utf8)?
            .write(to: artifact, atomically: true, encoding: .utf8)

        let harness = AppStateHarness()
        let state = harness.makeAppState(performInitialBootstrap: false)
        let store = state.previewReviewStore
        // The preview was planned from the card; Setup has since been pointed at another folder.
        harness.setupStore.sourcePath = "/Volumes/Other"
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.source", path: "/Volumes/Other", data: Data("other".utf8))
        )
        await store.load(
            artifactPath: artifact.path,
            destinationRoot: directory.path,
            sourceRoot: "/Volumes/Card/DCIM",
            folderStructure: .yyyyMMDD
        )

        // Setup's bookmark does not cover the preview's source, and nothing else opens it.
        guard case .unavailable = await state.batchClockSourceAccess() else {
            return XCTFail("the sheet must be blocked, not given the wrong folder's access")
        }
        XCTAssertTrue(harness.folderAccessService.scopedAccessRequests.isEmpty)

        // A bookmark that covers the preview's source is the one that is opened.
        state.batchClockFolderProbe = { $0 == "/Volumes/Card/DCIM" || $0 == readableSource.path }
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.sourceItem.0", path: "/Volumes/Card", data: Data("card".utf8))
        )
        if case .opened = await state.batchClockSourceAccess() {} else {
            XCTFail("a bookmark for the card should be opened")
        }
        XCTAssertEqual(harness.folderAccessService.scopedAccessRequests.last?.contains("manual.source"), false)

        // A source the app can read without a bookmark needs none.
        harness.preferencesStore.removeBookmark(for: "manual.sourceItem.0")
        await store.load(
            artifactPath: artifact.path,
            destinationRoot: directory.path,
            sourceRoot: readableSource.path,
            folderStructure: .yyyyMMDD
        )
        if case .notNeeded = await state.batchClockSourceAccess() {} else {
            XCTFail("a readable source needs no scope")
        }
    }

    // AGENTS-INVARIANT: 36
    @MainActor
    func testBatchClockSourceAccessDoesNotClaimAFailedBookmarkOpened() async throws {
        let harness = AppStateHarness()
        let state = harness.makeAppState(performInitialBootstrap: false)
        let path = try makeTemporaryFolder("Card").path
        harness.setupStore.sourcePath = path
        harness.preferencesStore.storeBookmark(FolderBookmark(key: "manual.source", path: path, data: Data(path.utf8)))
        let service = harness.folderAccessService
        service.scopeStartFailures = ["manual.source"]

        guard case .notNeeded = await state.batchClockSourceAccess() else {
            return XCTFail("The readable folder needs no scope, and none started")
        }
        state.batchClockFolderProbe = { _ in false }
        guard case .unavailable = await state.batchClockSourceAccess() else {
            return XCTFail("The bookmark failed and the app cannot open the folder")
        }
        XCTAssertTrue(service.openScopedAccessKeys.isEmpty)
    }

    // AGENTS-INVARIANT: 36
    @MainActor
    func testBatchClockSourceAccessRejectsMissingSingleFolderDespiteItsBookmark() async throws {
        let harness = AppStateHarness()
        let state = harness.makeAppState(performInitialBootstrap: false)
        let path = harness.photosStagingParent.appendingPathComponent("Removed").path
        harness.setupStore.sourcePath = path
        harness.preferencesStore.storeBookmark(FolderBookmark(key: "manual.source", path: path, data: Data(path.utf8)))

        guard case .unavailable = await state.batchClockSourceAccess() else {
            return XCTFail("A saved bookmark does not make a missing source readable")
        }
        XCTAssertEqual(harness.folderAccessService.mountingRequests.map(\.mounting), [.never])
        XCTAssertTrue(harness.folderAccessService.openScopedAccessKeys.isEmpty)
    }

    // AGENTS-INVARIANT: 36
    @MainActor
    func testBatchClockSourceAccessChecksWatchedFolderAfterOpeningWithoutMounting() async throws {
        let harness = AppStateHarness()
        let source = try makeTemporaryFolder("Watched")
        let state = try await pendingWatchedPreview(harness, sourceURL: source)
        let service = harness.folderAccessService
        service.mountingRequests = []
        guard case let .opened(scope) = await state.batchClockSourceAccess() else {
            return XCTFail("The watched folder is readable")
        }
        scope.close()
        try FileManager.default.removeItem(at: source)
        guard case .unavailable = await state.batchClockSourceAccess() else {
            return XCTFail("No correction when the watched source has disappeared")
        }
        XCTAssertEqual(service.mountingRequests.map(\.mounting), [.never, .never])
        XCTAssertTrue(service.openScopedAccessKeys.isEmpty)
    }

    // MARK: Camera clock access with several chosen folders (chronoframe-planning#138)

    /// The preview's source root is then the staging folder, which the app can
    /// always read. The chosen folders are what the pair lookup has to open.
    // AGENTS-INVARIANT: 36
    @MainActor
    func testBatchClockSourceAccessOpensEveryChosenFolderOfAStagedPreview() async throws {
        let fixture = try StagedClockPreview()
        defer { fixture.remove() }
        let harness = AppStateHarness()
        let state = harness.makeAppState(performInitialBootstrap: false)
        for (index, folder) in fixture.folders.enumerated() {
            harness.preferencesStore.storeBookmark(
                FolderBookmark(key: "manual.sourceItem.\(index)", path: folder.path, data: Data(folder.path.utf8))
            )
        }
        await fixture.load(into: state.previewReviewStore)

        guard case let .opened(scope) = await state.batchClockSourceAccess() else {
            return XCTFail("the chosen folders must be opened")
        }
        XCTAssertEqual(
            harness.folderAccessService.openScopedAccessKeys.flatMap { $0 }.sorted(),
            ["manual.sourceItem.0", "manual.sourceItem.1"]
        )
        XCTAssertEqual(harness.folderAccessService.mountingRequests.map(\.mounting), [.never, .never], "nothing is mounted")
        scope.close()
        XCTAssertTrue(harness.folderAccessService.openScopedAccessKeys.isEmpty, "every start needs its stop")
    }

    // AGENTS-INVARIANT: 36
    @MainActor
    func testBatchClockSourceAccessIsBlockedWhenOneChosenFolderCannotBeRead() async throws {
        let fixture = try StagedClockPreview()
        defer { fixture.remove() }
        let harness = AppStateHarness()
        let state = harness.makeAppState(performInitialBootstrap: false)
        let first = fixture.folders[0]
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.sourceItem.0", path: first.path, data: Data(first.path.utf8))
        )
        await fixture.load(into: state.previewReviewStore)

        // No bookmark covers the second folder, and the app may not open it.
        try fixture.deny(fixture.folders[1])
        guard case .unavailable = await state.batchClockSourceAccess() else {
            return XCTFail("pairs in the second folder would be missed")
        }
        XCTAssertTrue(harness.folderAccessService.openScopedAccessKeys.isEmpty, "nothing stays open when blocked")

        // A bookmark that no longer leads to the folder is no access either.
        let second = fixture.folders[1]
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.sourceItem.1", path: second.path, data: Data(second.path.utf8))
        )
        guard case .unavailable = await state.batchClockSourceAccess() else {
            return XCTFail("a bookmark that opens nothing must not count")
        }
        XCTAssertTrue(harness.folderAccessService.openScopedAccessKeys.isEmpty)
    }

    // AGENTS-INVARIANT: 36
    @MainActor
    func testBatchClockSourceAccessReusesTheSessionsAccessToTheChosenFolders() async throws {
        let fixture = try StagedClockPreview()
        defer { fixture.remove() }
        let harness = AppStateHarness()
        let state = harness.makeAppState(
            performInitialBootstrap: false,
            droppedItemStager: DroppedItemStager(stagingRoot: fixture.directory.appendingPathComponent("list"))
        )
        await state.addSourceItems(fixture.folders)
        await fixture.load(into: state.previewReviewStore)
        let access = harness.folderAccessService
        let session = access.openScopedAccessKeys
        XCTAssertFalse(session.isEmpty, "Setup holds access to the listed folders")
        let requests = access.scopedAccessRequests.count

        guard case let .opened(scope) = await state.batchClockSourceAccess() else {
            return XCTFail("the session's access covers both folders")
        }
        XCTAssertEqual(access.scopedAccessRequests.count, requests, "no second start")

        // Closing the sheet's scope must not stop the access Setup holds.
        scope.close()
        XCTAssertEqual(access.openScopedAccessKeys, session)

        guard case let .opened(second) = await state.batchClockSourceAccess() else {
            return XCTFail("the session's access still covers both folders")
        }

        // The list changes while the sheet is still reading: its access stays.
        await state.removeSourceItem(fixture.folders[1])
        XCTAssertTrue(session.allSatisfy(access.openScopedAccessKeys.contains))
        second.close()
        XCTAssertFalse(session.contains { access.openScopedAccessKeys.contains($0) }, "released with the sheet's work")
    }

    /// Setup's list was edited after the preview: what is needed is still every
    /// folder the preview was planned from, and nothing else.
    // AGENTS-INVARIANT: 36
    @MainActor
    func testBatchClockSourceAccessNeedsThePreviewsFoldersAfterTheListWasEdited() async throws {
        let fixture = try StagedClockPreview()
        defer { fixture.remove() }
        let harness = AppStateHarness()
        let state = harness.makeAppState(performInitialBootstrap: false)
        let kept = fixture.folders[0]
        let added = fixture.directory.appendingPathComponent("C", isDirectory: true)
        try FileManager.default.createDirectory(at: added, withIntermediateDirectories: true)
        for (index, folder) in [kept, added].enumerated() {
            harness.preferencesStore.storeBookmark(
                FolderBookmark(key: "manual.sourceItem.\(index)", path: folder.path, data: Data(folder.path.utf8))
            )
        }
        await fixture.load(into: state.previewReviewStore)

        // The removed folder can still be read, so only the kept one needs opening.
        guard case let .opened(scope) = await state.batchClockSourceAccess() else {
            return XCTFail("both of the preview's folders can be read")
        }
        XCTAssertEqual(harness.folderAccessService.scopedAccessRequests, [["manual.sourceItem.0"]])
        scope.close()

        try fixture.deny(fixture.folders[1])
        guard case .unavailable = await state.batchClockSourceAccess() else {
            return XCTFail("the removed folder's files are still in the preview")
        }
    }

    /// A share that has stopped answering must not freeze the window
    /// (chronoframe-planning#127): the sheet gives up, and touches nothing more.
    // AGENTS-INVARIANT: 36
    @MainActor
    func testBatchClockSourceAccessGivesUpOnASilentFolderWithoutHoldingTheMainActor() async throws {
        let fixture = try StagedClockPreview()
        defer { fixture.remove() }
        let harness = AppStateHarness()
        let state = harness.makeAppState(performInitialBootstrap: false)
        for (index, folder) in fixture.folders.enumerated() {
            harness.preferencesStore.storeBookmark(
                FolderBookmark(key: "manual.sourceItem.\(index)", path: folder.path, data: Data(folder.path.utf8))
            )
        }
        await fixture.load(into: state.previewReviewStore)
        let share = SlowFolder("A")
        state.sourceProbeTimeout = .milliseconds(500)
        state.batchClockFolderProbe = { path in await share.isPresent(path) }
        let answer = BatchClockAccessAnswer()

        let asking = Task { @MainActor in
            if case .unavailable = await state.batchClockSourceAccess() {
                answer.isBlocked = true
            }
            answer.hasArrived = true
        }
        // This runs on the main actor while the question is still unanswered.
        await share.waitUntilAsked(times: 1)
        XCTAssertFalse(answer.hasArrived)

        await asking.value
        XCTAssertTrue(answer.isBlocked, "no answer is no access")
        XCTAssertTrue(harness.folderAccessService.scopedAccessRequests.isEmpty)
        await share.wake()
    }

    // AGENTS-INVARIANT: 36
    @MainActor
    func testBatchClockSourceAccessReleasesWhatItOpenedWhenAFolderThenStaysSilent() async throws {
        let fixture = try StagedClockPreview()
        defer { fixture.remove() }
        let harness = AppStateHarness()
        let state = harness.makeAppState(performInitialBootstrap: false)
        for (index, folder) in fixture.folders.enumerated() {
            harness.preferencesStore.storeBookmark(
                FolderBookmark(key: "manual.sourceItem.\(index)", path: folder.path, data: Data(folder.path.utf8))
            )
        }
        await fixture.load(into: state.previewReviewStore)
        let share = ShareThatStopsOnceOpened()
        state.sourceProbeTimeout = .milliseconds(200)
        state.batchClockFolderProbe = { path in await share.canOpen(path) }

        guard case .unavailable = await state.batchClockSourceAccess() else {
            return XCTFail("a folder that never answers can't be read for pairs")
        }

        XCTAssertEqual(harness.folderAccessService.scopedAccessRequests.count, 1)
        XCTAssertTrue(harness.folderAccessService.openScopedAccessKeys.isEmpty)
        await share.wake()
    }

    /// PR #321: the preview after an unlock follows the finished copy, never whatever
    /// Setup has since been pointed at.
    @MainActor
    func testUnlockRequestedFromFinishedRunStartsNothingWhenSetupChangedSinceTheCopy() async {
        let harness = AppStateHarness()
        let state = makeMeteredState(harness: harness, organizeUsed: 500)
        harness.engine.preflightResult = .success(RunPreflight(
            configuration: RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: "/tmp/destination"),
            resolvedSourcePath: "/tmp/source",
            resolvedDestinationPath: "/tmp/destination"
        ))
        harness.engine.startMode = .events([
            .complete(RunSummary(
                status: .finished,
                title: "Transfer complete",
                metrics: RunMetrics(copiedCount: 1),
                artifacts: RunArtifactPaths(destinationRoot: "/tmp/destination")
            ))
        ])
        await state.startTransfer()
        state.confirmRunPrompt()
        let transferred = await waitForCondition { harness.runSessionStore.summary?.status == .finished }
        XCTAssertTrue(transferred)
        let preflightsBefore = harness.engine.preflightConfigurations.count

        harness.setupStore.sourcePath = "/tmp/some-other-folder"
        state.requestUnlockForPlan(requested: 6_000, fromFinishedRun: true)
        await state.retryAfterUnlock()

        XCTAssertEqual(harness.engine.preflightConfigurations.count, preflightsBefore)
        XCTAssertEqual(harness.engine.startConfigurations.count, 1, "Only the finished copy ever started")
    }

    @MainActor
    func testUnlockRequestedFromThePreviewStartsNothingAfterPurchase() async {
        let harness = AppStateHarness()
        let state = makeMeteredState(harness: harness, organizeUsed: 120)

        state.requestUnlockForPlan(requested: 600)
        await state.retryAfterUnlock()

        XCTAssertNil(state.requestedUnlockRefusal)
        XCTAssertTrue(harness.engine.startConfigurations.isEmpty)
        XCTAssertTrue(harness.engine.preflightConfigurations.isEmpty)
    }

    @MainActor
    func testDismissingAnUnlockRequestedFromFinishedRunStartsNothingLater() async {
        let harness = AppStateHarness()
        let state = makeMeteredState(harness: harness, organizeUsed: 500)

        state.requestUnlockForPlan(requested: 6_000, fromFinishedRun: true)
        state.dismissUnlockSheet()
        state.requestUnlockForPlan(requested: 6_000)
        await state.retryAfterUnlock()

        XCTAssertTrue(harness.engine.startConfigurations.isEmpty)
    }

    // MARK: - Free removal batch (FRX C-13)

    /// A store of its own, so no saved review lands in the user's Application Support.
    @MainActor
    private func scannedDedupeStore(
        _ clusters: [DuplicateCluster],
        engine: MockDeduplicateEngine
    ) async throws -> DeduplicateSessionStore {
        engine.clustersToEmit = clusters
        // Members of an exact group share one identity, which is what makes the group identical.
        var identities: [String: FileIdentity] = [:]
        for cluster in clusters {
            for member in cluster.members {
                identities[member.path] = FileIdentity(size: member.size, digest: "exact-\(cluster.id.uuidString)")
            }
        }
        engine.summary = DeduplicateSummary(scanSnapshot: DeduplicateScanSnapshot(identitiesByPath: identities))
        let suiteName = temporaryDefaultsSuiteName("AppStateTests-dedupe")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateTests-dedupe-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = DeduplicateSessionStore(
            engine: engine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: defaults),
            reviewSnapshotStore: DeduplicateReviewFileSnapshotStore(directory: directory),
            saveDebounceNanoseconds: 60_000_000_000
        )
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/tmp/destination"))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        return store
    }

    /// Two exact groups of three files each: reviewing both makes a four-file plan.
    @MainActor
    private func twoExactGroups() -> [DuplicateCluster] {
        (1...2).map { index in
            let members = [
                PhotoCandidate(path: "/tmp/destination/g\(index)/keep.jpg", size: 100, modificationTime: 0),
                PhotoCandidate(path: "/tmp/destination/g\(index)/d1.jpg", size: 100, modificationTime: 0),
                PhotoCandidate(path: "/tmp/destination/g\(index)/d2.jpg", size: 100, modificationTime: 0),
            ]
            return DuplicateCluster(
                kind: .exactDuplicate,
                members: members,
                suggestedKeeperIDs: [members[0].id],
                bytesIfPruned: 200,
                annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
            )
        }
    }

    @MainActor
    func testDeduplicateReviewLanesScenarioSeedsThreeLanesAndAnOverAllowancePlan() async throws {
        let state = UITestAppStateFactory.make(scenario: .deduplicateReviewLanes)
        let store = state.deduplicateSessionStore
        let ready = await waitForCondition(timeoutNanoseconds: 3_000_000_000) {
            store.status == .readyToReview && store.approvedClusterIDs.count == 2
        }
        XCTAssertTrue(ready)

        XCTAssertTrue(state.isAppStoreChannel)
        XCTAssertEqual(state.trialStatusStore.status.remaining(for: .dedupe), 2)
        XCTAssertEqual(store.clusters.count, 14)
        XCTAssertEqual(store.approvedClusterIDs.count, 2, "The first two exact groups are accepted")
        XCTAssertEqual(store.laneSummaries[.identical]?.groups, 4)
        XCTAssertEqual(store.laneSummaries[.nearlyIdentical]?.groups, 3)
        XCTAssertEqual(store.laneSummaries[.lookAtEach]?.groups, 5)
        XCTAssertEqual(store.reviewedDeletionPlan().count, 4, "Two reviewed groups of three keep one each")
        XCTAssertEqual(store.freeBatchOffer(remaining: 2)?.plan.count, 2)
    }

    @MainActor
    func testRequestUnlockForDuplicatesPresentsDedupeRefusal() {
        let harness = AppStateHarness()
        let state = makeMeteredState(harness: harness)
        XCTAssertNil(state.unlockRefusal)

        state.requestUnlockForDuplicates(requested: 4, remaining: 2)

        let expected = TrialAuthorizationRefusal.allowanceSpent(
            TrialRefusal(meter: .dedupe, requested: 4, remaining: 2)
        )
        XCTAssertEqual(state.requestedUnlockRefusal, expected)
        XCTAssertEqual(state.unlockRefusal, expected)
        XCTAssertFalse(harness.deduplicateSessionStore.isWorking, "Presenting the sheet starts nothing")
        XCTAssertEqual(harness.deduplicateEngine.commitCallCount, 0)

        state.dismissUnlockSheet()
        XCTAssertNil(state.unlockRefusal)
    }

    @MainActor
    func testOfferedFreeDedupeBatchOnlyForAllowanceSpentWithRemaining() async throws {
        let harness = AppStateHarness()
        let store = try await scannedDedupeStore(twoExactGroups(), engine: harness.deduplicateEngine)
        store.acceptSuggestions(in: .identical)
        XCTAssertEqual(store.reviewedDeletionPlan().count, 4)
        let state = makeMeteredState(harness: harness, deduplicateSessionStore: store)

        XCTAssertNil(state.offeredFreeDedupeBatch, "No refusal, no offer")

        state.requestUnlockForDuplicates(requested: 4, remaining: 2)
        let offer = try XCTUnwrap(state.offeredFreeDedupeBatch)
        XCTAssertEqual(offer.plan.count, 2)
        XCTAssertEqual(offer.deferredFileCount, 2)
        XCTAssertEqual(offer.plan, store.freeBatchOffer(remaining: 2)?.plan)

        state.requestUnlockForDuplicates(requested: 4, remaining: 0)
        XCTAssertNil(state.offeredFreeDedupeBatch, "Nothing is left to spend")

        state.requestUnlockForDuplicates(requested: 4, remaining: 100)
        XCTAssertNil(state.offeredFreeDedupeBatch, "A plan that fits needs no batch")

        state.requestUnlockForPlan(requested: 4)
        XCTAssertNil(state.offeredFreeDedupeBatch, "An organize refusal never offers a removal batch")
    }

    @MainActor
    func testOfferedFreeDedupeBatchFollowsARefusedCommit() async throws {
        let harness = AppStateHarness()
        harness.deduplicateEngine.commitError = TrialAuthorizationError(refusal: .allowanceSpent(
            TrialRefusal(meter: .dedupe, requested: 4, remaining: 2)
        ))
        let store = try await scannedDedupeStore(twoExactGroups(), engine: harness.deduplicateEngine)
        store.acceptSuggestions(in: .identical)
        let state = makeMeteredState(harness: harness, deduplicateSessionStore: store)

        store.commitReviewed(configuration: DeduplicateConfiguration(destinationPath: "/tmp/destination"))
        let refused = await waitForCondition { store.lastRefusal != nil }
        XCTAssertTrue(refused)

        XCTAssertEqual(state.offeredFreeDedupeBatch?.plan.count, 2)
    }

    /// A refused commit leaves the review paused, and the confirmation dialog
    /// lives on the review footer. The sheet's free removal has to bring the
    /// review back, or the button would close the sheet onto an idle screen.
    @MainActor
    func testRunOfferedFreeDedupeBatchResumesAReviewTheRefusalPaused() async throws {
        let harness = AppStateHarness()
        harness.deduplicateEngine.commitError = TrialAuthorizationError(refusal: .allowanceSpent(
            TrialRefusal(meter: .dedupe, requested: 4, remaining: 2)
        ))
        let store = try await scannedDedupeStore(twoExactGroups(), engine: harness.deduplicateEngine)
        store.acceptSuggestions(in: .identical)
        let state = makeMeteredState(harness: harness, deduplicateSessionStore: store)
        store.commitReviewed(configuration: DeduplicateConfiguration(destinationPath: "/tmp/destination"))
        let refused = await waitForCondition { store.lastRefusal != nil }
        XCTAssertTrue(refused)
        XCTAssertEqual(store.status, .idle, "premise: the refusal paused the review")
        let commitsSoFar = harness.deduplicateEngine.commitCallCount

        state.runOfferedFreeDedupeBatch()

        XCTAssertEqual(store.status, .readyToReview, "The review, and its confirmation dialog, are back on screen")
        XCTAssertTrue(store.wantsFreeBatchConfirmation)
        XCTAssertNil(state.unlockRefusal, "The sheet closes")
        XCTAssertEqual(harness.deduplicateEngine.commitCallCount, commitsSoFar, "Nothing is committed without that dialog")
        XCTAssertNil(store.preparedCommitPlan)
        XCTAssertEqual(store.reviewedDeletionPlan().count, 4, "The reviewed choices are untouched")
    }

    @MainActor
    func testRunOfferedFreeDedupeBatchAsksForConfirmationOnly() async throws {
        let harness = AppStateHarness()
        let store = try await scannedDedupeStore(twoExactGroups(), engine: harness.deduplicateEngine)
        store.acceptSuggestions(in: .identical)
        let state = makeMeteredState(harness: harness, deduplicateSessionStore: store)

        // No offer, nothing happens.
        state.runOfferedFreeDedupeBatch()
        XCTAssertFalse(store.wantsFreeBatchConfirmation)

        state.requestUnlockForDuplicates(requested: 4, remaining: 2)
        XCTAssertNotNil(state.unlockRefusal)

        state.runOfferedFreeDedupeBatch()

        XCTAssertNil(state.unlockRefusal, "The sheet closes")
        XCTAssertTrue(store.wantsFreeBatchConfirmation, "The review screen opens its confirmation dialog")
        XCTAssertEqual(harness.deduplicateEngine.commitCallCount, 0, "Nothing is committed without that dialog")
        XCTAssertNil(harness.deduplicateEngine.lastCommitPlan)
        XCTAssertEqual(store.status, .readyToReview)
        XCTAssertNil(store.preparedCommitPlan, "The batch is frozen by the dialog, not here")
        XCTAssertEqual(store.reviewedDeletionPlan().count, 4, "The reviewed choices are untouched")
    }

    @MainActor
    func testDismissUnlockSheetClearsRequestedRefusal() {
        let harness = AppStateHarness()
        let state = makeMeteredState(harness: harness)
        state.requestUnlockForPlan(requested: 600)
        XCTAssertNotNil(state.unlockRefusal)

        state.dismissUnlockSheet()

        XCTAssertNil(state.requestedUnlockRefusal)
        XCTAssertNil(state.unlockRefusal)
    }

    @MainActor
    func testRetryAfterUnlockWithRequestedRefusalStartsNothing() async {
        let harness = AppStateHarness()
        let state = makeMeteredState(harness: harness)
        state.requestUnlockForPlan(requested: 600)
        XCTAssertNotNil(state.unlockRefusal)

        await state.retryAfterUnlock()

        XCTAssertNil(state.requestedUnlockRefusal)
        XCTAssertNil(state.unlockRefusal, "The sheet must not reopen for an unlocked customer")
        XCTAssertTrue(harness.engine.preflightConfigurations.isEmpty)
        XCTAssertTrue(harness.engine.startConfigurations.isEmpty)
        XCTAssertTrue(harness.engine.startBatches.isEmpty)
        XCTAssertNil(harness.runSessionStore.prompt)
        XCTAssertNil(harness.runSessionStore.summary)
        XCTAssertFalse(harness.deduplicateSessionStore.isWorking)
    }

    @MainActor
    func testRetryAfterUnlockClearsAStaleRequestedRefusalBehindARunRefusal() async {
        let harness = AppStateHarness()
        let state = makeMeteredState(harness: harness)
        state.requestUnlockForPlan(requested: 600)
        harness.engine.startMode = .fails(TrialAuthorizationError(refusal: .allowanceSpent(
            TrialRefusal(meter: .organize, requested: 600, remaining: 0)
        )))
        await state.startPreview()
        let refused = await waitForCondition { harness.runSessionStore.lastRefusal != nil }
        XCTAssertTrue(refused)
        harness.engine.startMode = .events([])

        await state.retryAfterUnlock()

        XCTAssertNil(state.requestedUnlockRefusal)
        XCTAssertNil(state.unlockRefusal)
    }

    // MARK: - Undo this copy (FRX C-04)

    /// A destination folder owned by the test, holding two organize receipts and
    /// one copied photo, so a revert request can be checked against exactly one
    /// receipt and nothing else can go missing.
    private struct UndoFixture {
        let destination: URL
        let receipt: URL
        let otherReceipt: URL
        let photo: URL
    }

    private func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    private func makeUndoFixture() throws -> UndoFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("frx-undo-\(UUID().uuidString)", isDirectory: true)
        let logs = root.appendingPathComponent(".organize_logs", isDirectory: true)
        let month = root.appendingPathComponent("2026/10", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: month, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let receipt = logs.appendingPathComponent("audit_receipt_20261128_101500_\(UUID().uuidString).json")
        let otherReceipt = logs.appendingPathComponent("audit_receipt_20261101_090000_\(UUID().uuidString).json")
        let photo = month.appendingPathComponent("IMG_0001.jpg")
        try Data("{}".utf8).write(to: receipt)
        try Data("{}".utf8).write(to: otherReceipt)
        try Data([0xFF, 0xD8]).write(to: photo)
        return UndoFixture(destination: root, receipt: receipt, otherReceipt: otherReceipt, photo: photo)
    }

    /// An app state whose run session talks to a recording engine, because the
    /// shared mock engine refuses to revert and so records nothing.
    @MainActor
    private func makeUndoState(
        harness: AppStateHarness,
        engine: UndoRecordingEngine
    ) -> AppState {
        let runSessionStore = RunSessionStore(
            engine: engine,
            logStore: harness.runLogStore,
            historyStore: harness.historyStore
        )
        return AppState(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            runLogStore: harness.runLogStore,
            historyStore: harness.historyStore,
            runSessionStore: runSessionStore,
            deduplicateSessionStore: harness.deduplicateSessionStore,
            photosImportStore: PhotosImportStore(
                access: AppStatePhotosAccessStub(),
                catalog: AppStatePhotosCatalogStub(),
                exporter: AppStatePhotosExporterStub(),
                stagingParentURL: harness.photosStagingParent
            ),
            guardianStore: harness.makeGuardianStore(),
            verifyStore: harness.makeVerifyStore(),
            folderAccessService: harness.folderAccessService,
            finderService: harness.finderService,
            profilesRepository: harness.repository,
            performInitialBootstrap: false,
            restoreBookmarksDuringBootstrap: false,
            volumeClassifier: AppStateHarness.localClassifier
        )
    }

    /// Runs one organize session to its end and waits for History to read the
    /// destination, as the app does when a run finishes.
    @MainActor
    private func finishRun(
        appState: AppState,
        engine: UndoRecordingEngine,
        fixture: UndoFixture,
        mode: RunMode,
        status: RunStatus,
        receiptPath: String?
    ) async {
        let configuration = RunConfiguration(
            mode: mode,
            sourcePath: "/tmp/source",
            destinationPath: fixture.destination.path
        )
        engine.preflightResult = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: "/tmp/source",
            resolvedDestinationPath: fixture.destination.path
        )
        let summary = RunSummary(
            status: status,
            title: "Done",
            metrics: RunMetrics(discoveredCount: 3, plannedCount: 3, copiedCount: 3),
            artifacts: RunArtifactPaths(
                destinationRoot: fixture.destination.path,
                logsDirectoryPath: fixture.destination.appendingPathComponent(".organize_logs").path,
                receiptPath: receiptPath
            )
        )
        engine.startEvents = [.complete(summary)]
        engine.revertEvents = [.complete(summary)]

        let store = appState.runSessionStore
        if mode == .revert {
            store.requestRevert(receiptURL: fixture.receipt, destinationRoot: fixture.destination.path)
        } else {
            await store.requestRun(mode: mode, configuration: configuration)
            if mode == .transfer {
                store.confirmPrompt()
            }
        }
        _ = await waitForCondition(timeoutNanoseconds: 3_000_000_000) {
            store.summary?.status == status
        }
        _ = await waitForCondition(timeoutNanoseconds: 3_000_000_000) {
            appState.historyStore.entries.contains { $0.kind == .auditReceipt }
        }
    }

    @MainActor
    func testLastCopyUndoEntryMatchesReceiptPath() async throws {
        let harness = AppStateHarness()
        let fixture = try makeUndoFixture()
        let engine = UndoRecordingEngine()
        let appState = makeUndoState(harness: harness, engine: engine)

        await finishRun(
            appState: appState, engine: engine, fixture: fixture, mode: .transfer, status: .finished,
            receiptPath: fixture.receipt.path
        )

        let entry = try XCTUnwrap(appState.lastCopyUndoEntry)
        XCTAssertEqual(entry.kind, .auditReceipt)
        // History lists the folder through its real location (/private/var for
        // a temp folder), so the same file can carry a different spelling.
        XCTAssertEqual(resolved(entry.path), resolved(fixture.receipt.path))
        XCTAssertNotEqual(resolved(entry.path), resolved(fixture.otherReceipt.path))
    }

    @MainActor
    func testNoUndoEntryWithoutReceiptPath() async throws {
        let harness = AppStateHarness()
        let fixture = try makeUndoFixture()
        let engine = UndoRecordingEngine()
        let appState = makeUndoState(harness: harness, engine: engine)

        await finishRun(
            appState: appState, engine: engine, fixture: fixture, mode: .transfer, status: .finished,
            receiptPath: nil
        )
        XCTAssertFalse(appState.historyStore.entries.isEmpty, "History has the receipts, the summary just does not name one")
        XCTAssertNil(appState.lastCopyUndoEntry)

        // A receipt path History has not indexed is not an Undo target either.
        let unindexed = fixture.destination
            .appendingPathComponent(".organize_logs/audit_receipt_19990101_000000_\(UUID().uuidString).json").path
        await finishRun(
            appState: appState, engine: engine, fixture: fixture, mode: .transfer, status: .finished,
            receiptPath: unindexed
        )
        XCTAssertNil(appState.lastCopyUndoEntry)
    }

    @MainActor
    func testNoUndoEntryForPreviewOrRevertRuns() async throws {
        let harness = AppStateHarness()
        let fixture = try makeUndoFixture()
        let engine = UndoRecordingEngine()
        let appState = makeUndoState(harness: harness, engine: engine)

        // Nothing has run yet.
        XCTAssertNil(appState.lastCopyUndoEntry)

        await finishRun(
            appState: appState, engine: engine, fixture: fixture, mode: .preview, status: .dryRunFinished,
            receiptPath: fixture.receipt.path
        )
        XCTAssertEqual(appState.runSessionStore.summary?.status, .dryRunFinished)
        XCTAssertNil(appState.lastCopyUndoEntry, "A preview copied nothing, so there is nothing to undo")

        await finishRun(
            appState: appState, engine: engine, fixture: fixture, mode: .revert, status: .reverted,
            receiptPath: fixture.receipt.path
        )
        XCTAssertEqual(appState.runSessionStore.summary?.status, .reverted)
        XCTAssertNil(appState.lastCopyUndoEntry, "An undo is not itself offered for undoing")
    }

    @MainActor
    func testCopyCompleteFixtureOffersUndo() async throws {
        let appState = UITestAppStateFactory.make(scenario: .runCopyComplete)
        let finished = await waitForCondition(timeoutNanoseconds: 3_000_000_000) {
            appState.runSessionStore.summary?.status == .finished
        }
        XCTAssertTrue(finished)
        let receiptPath = try XCTUnwrap(appState.runSessionStore.summary?.artifacts.receiptPath)
        let offered = await waitForCondition(timeoutNanoseconds: 3_000_000_000) {
            appState.lastCopyUndoEntry != nil
        }

        XCTAssertTrue(offered, "Undo must still be offered once the finished run has re-read History")
        XCTAssertEqual(appState.lastCopyUndoEntry?.kind, .auditReceipt)
        XCTAssertEqual(
            appState.lastCopyUndoEntry.map { resolved($0.path) },
            resolved(receiptPath)
        )
    }

    // AGENTS-INVARIANT: 8
    @MainActor
    func testUndoLastCopyRevertsThatReceiptOnly() async throws {
        let harness = AppStateHarness()
        let fixture = try makeUndoFixture()
        let engine = UndoRecordingEngine()
        let appState = makeUndoState(harness: harness, engine: engine)

        // Nothing to undo yet: the request is a no-op.
        appState.undoLastCopy()
        XCTAssertTrue(engine.revertRequests.isEmpty)

        await finishRun(
            appState: appState, engine: engine, fixture: fixture, mode: .transfer, status: .finished,
            receiptPath: fixture.receipt.path
        )
        XCTAssertNotNil(appState.lastCopyUndoEntry)

        appState.undoLastCopy()
        let requested = await waitForCondition { engine.revertRequests.count == 1 }

        XCTAssertTrue(requested)
        XCTAssertEqual(engine.revertRequests.count, 1, "Exactly one revert is requested")
        XCTAssertEqual(engine.revertRequests.first.map { resolved($0.receiptURL.path) }, resolved(fixture.receipt.path))
        XCTAssertEqual(engine.revertRequests.first.map { resolved($0.destinationRoot) }, resolved(fixture.destination.path))
        // The revert goes through the engine only: Undo itself removes nothing.
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.receipt.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.otherReceipt.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.photo.path))
        XCTAssertEqual(appState.organizeSubSelection, .run)
    }

    // MARK: - Protected folders (PRF C-08)

    @MainActor
    private func protectedFoldersRig() throws -> ProtectedFoldersRig {
        let rig = try ProtectedFoldersRig()
        addTeardownBlock { @MainActor in rig.tearDown() }
        return rig
    }

    /// One exact group: a keeper outside the folder and a copy inside "Albums/Best Of".
    @MainActor
    private func protectedFolderGroup(_ rig: ProtectedFoldersRig) -> DuplicateCluster {
        let keeper = PhotoCandidate(path: rig.absolutePath("Other/keep.jpg"), size: 100, modificationTime: 0)
        let copy = PhotoCandidate(path: rig.absolutePath("Albums/Best Of/copy.jpg"), size: 100, modificationTime: 0)
        return DuplicateCluster(
            kind: .exactDuplicate,
            members: [keeper, copy],
            suggestedKeeperIDs: [keeper.id],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
        )
    }

    // AGENTS-INVARIANT: 35
    /// In the sandboxed app the resolver's `lstat` of each protected folder fails unless the
    /// Deduplicate folder's bookmark scope is held, and a failed check reads as "unavailable",
    /// which blocks every removal. The rules must be resolved inside that scope, and the scope
    /// closed again afterwards.
    @MainActor
    func testProtectedFoldersAreResolvedWhileTheDeduplicateFolderScopeIsHeld() throws {
        var observer: ScopeObservingRulesStore?
        let rig = try ProtectedFoldersRig(wrapRulesStore: { store, folderAccess in
            let wrapped = ScopeObservingRulesStore(base: store) { folderAccess.openScopedAccessKeys }
            observer = wrapped
            return wrapped
        })
        addTeardownBlock { @MainActor in rig.tearDown() }
        try rig.saveRules(["Albums/Best Of"])
        rig.harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "deduplicate.destination", path: rig.root.path, data: Data([1]))
        )

        rig.appState.refreshDeduplicateFolderRules()

        let openScopesDuringLoad = try XCTUnwrap(observer).openScopesAtLoad
        XCTAssertEqual(openScopesDuringLoad.count, 1)
        XCTAssertTrue(
            openScopesDuringLoad.first?.contains { $0.contains("deduplicate.destination") } ?? false,
            "The Deduplicate folder's scope must be open while its protected folders are checked; got \(openScopesDuringLoad)"
        )
        XCTAssertTrue(rig.harness.folderAccessService.openScopedAccessKeys.isEmpty, "The scope is closed afterwards")
        XCTAssertEqual(rig.appState.deduplicateFolderRules.protectedFolders, [rig.absolutePath("Albums/Best Of")])
        XCTAssertTrue(rig.appState.deduplicateFolderRules.problems.isEmpty)
    }

    /// "Protect This Folder" validates the folder (exists, is a directory, is not a link) and writes
    /// the list. In the sandbox the validation fails with "not a folder" unless the Deduplicate
    /// folder's scope is open, because the scan's scope has closed by the time of the review.
    /// The validation itself is a pure call on the rules value, so this pins the scope across the
    /// whole operation: it is open at the first read and at the write, with the validation between.
    // AGENTS-INVARIANT: 35
    @MainActor
    func testAddingAProtectedFolderHoldsTheDeduplicateFolderScope() throws {
        var observer: ScopeObservingRulesStore?
        let rig = try ProtectedFoldersRig(wrapRulesStore: { store, folderAccess in
            let wrapped = ScopeObservingRulesStore(base: store) { folderAccess.openScopedAccessKeys }
            observer = wrapped
            return wrapped
        })
        addTeardownBlock { @MainActor in rig.tearDown() }
        rig.harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "deduplicate.destination", path: rig.root.path, data: Data([1]))
        )

        rig.appState.addProtectedFolder(rig.bestOf)

        let wrapped = try XCTUnwrap(observer)
        let firstLoad = try XCTUnwrap(wrapped.openScopesAtLoad.first)
        XCTAssertTrue(
            firstLoad.contains { $0.contains("deduplicate.destination") },
            "The scope must already be open when the add starts validating; got \(wrapped.openScopesAtLoad)"
        )
        let atSave = try XCTUnwrap(wrapped.openScopesAtSave.first)
        XCTAssertTrue(
            atSave.contains { $0.contains("deduplicate.destination") },
            "The scope must still be open when the list is written; got \(atSave)"
        )
        XCTAssertTrue(rig.harness.folderAccessService.openScopedAccessKeys.isEmpty, "The scope is closed afterwards")
        XCTAssertEqual(rig.appState.deduplicateFolderRules.protectedFolders, [rig.absolutePath("Albums/Best Of")])
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testRemovingAndResettingProtectedFoldersHoldTheDeduplicateFolderScope() throws {
        var observer: ScopeObservingRulesStore?
        let rig = try ProtectedFoldersRig(wrapRulesStore: { store, folderAccess in
            let wrapped = ScopeObservingRulesStore(base: store) { folderAccess.openScopedAccessKeys }
            observer = wrapped
            return wrapped
        })
        addTeardownBlock { @MainActor in rig.tearDown() }
        rig.harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "deduplicate.destination", path: rig.root.path, data: Data([1]))
        )
        try rig.saveRules(["Albums/Best Of"])
        let wrapped = try XCTUnwrap(observer)
        func holdsScope(_ scopes: ArraySlice<[[String]]>) -> Bool {
            !scopes.isEmpty && scopes.allSatisfy { $0.contains { $0.contains("deduplicate.destination") } }
        }

        let loadsBefore = wrapped.openScopesAtLoad.count
        rig.appState.removeProtectedFolder(relativePath: "Albums/Best Of")
        XCTAssertTrue(
            holdsScope(wrapped.openScopesAtLoad[loadsBefore...]),
            "Removing reads the list inside the scope (the identity of the folder needs it); got \(wrapped.openScopesAtLoad)"
        )
        XCTAssertTrue(
            holdsScope(wrapped.openScopesAtSave[...]),
            "Removing writes the list inside the scope; got \(wrapped.openScopesAtSave)"
        )

        try rig.writeUnreadableRulesFile()
        rig.appState.resetProtectedFolders()
        XCTAssertTrue(
            holdsScope(wrapped.openScopesAtRemove[...]),
            "Resetting deletes the list inside the scope; got \(wrapped.openScopesAtRemove)"
        )
        XCTAssertTrue(rig.harness.folderAccessService.openScopedAccessKeys.isEmpty)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testScanConfigurationCarriesResolvedProtectedFolders() async throws {
        let rig = try protectedFoldersRig()
        try rig.saveRules(["Albums/Best Of"])

        rig.appState.startDeduplicateScan()

        let scanned = await waitForCondition { rig.harness.deduplicateEngine.lastScanConfiguration != nil }
        XCTAssertTrue(scanned)
        XCTAssertEqual(
            rig.harness.deduplicateEngine.lastScanConfiguration?.protectedFolders,
            [rig.absolutePath("Albums/Best Of")],
            "The scan must be built from the rules resolved at the moment it starts"
        )
        XCTAssertEqual(rig.appState.deduplicateFolderRules.protectedFolders, [rig.absolutePath("Albums/Best Of")])
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testCommitConfigurationCarriesResolvedProtectedFolders() async throws {
        let rig = try protectedFoldersRig()
        let group = protectedFolderGroup(rig)
        rig.harness.deduplicateEngine.clustersToEmit = [group]
        try rig.saveRules(["Albums/Best Of"])
        rig.appState.startDeduplicateScan()
        let ready = await waitForCondition { rig.harness.deduplicateSessionStore.status == .readyToReview }
        XCTAssertTrue(ready)
        rig.harness.deduplicateSessionStore.acceptSuggestionsForCluster(group)

        // The list changes after the scan; the commit must see the list as it is now.
        try rig.saveRules(["Albums/Best Of", "Albums/Other"])
        rig.appState.commitDeduplicateDecisions()

        let committed = await waitForCondition { rig.harness.deduplicateEngine.commitCallCount == 1 }
        XCTAssertTrue(committed)
        XCTAssertEqual(
            rig.harness.deduplicateEngine.lastCommitConfiguration?.protectedFolders,
            [rig.absolutePath("Albums/Best Of"), rig.absolutePath("Albums/Other")]
        )
        let plan = try XCTUnwrap(rig.harness.deduplicateEngine.lastCommitPlan)
        XCTAssertFalse(
            plan.pathsToDelete.contains(rig.absolutePath("Albums/Best Of/copy.jpg")),
            "A file in a protected folder never reaches the commit"
        )
    }

    /// Entered where the person enters it: protect a folder, move it and leave a link in its place,
    /// then scan and clean up. The scan lists the moved photo outside every protected folder, so
    /// only the folder check can stop it (chronoframe-planning#166).
    // AGENTS-INVARIANT: 35
    @MainActor
    func testAProtectedFolderReplacedByALinkStopsEveryRemoval() async throws {
        let rig = try protectedFoldersRig()
        let files = FileManager.default
        let kept = rig.root.appendingPathComponent("Albums/Best Of", isDirectory: true)
        try files.createDirectory(at: kept, withIntermediateDirectories: true)
        rig.appState.addProtectedFolder(kept)
        XCTAssertNil(rig.appState.transientErrorMessage)
        let moved = rig.root.appendingPathComponent("Moved", isDirectory: true)
        try files.moveItem(at: kept, to: moved)
        try files.createSymbolicLink(at: kept, withDestinationURL: moved)

        let keeper = PhotoCandidate(path: rig.absolutePath("Other/keep.jpg"), size: 100, modificationTime: 0)
        let copy = PhotoCandidate(path: rig.absolutePath("Moved/copy.jpg"), size: 100, modificationTime: 0)
        let group = DuplicateCluster(
            kind: .exactDuplicate,
            members: [keeper, copy],
            suggestedKeeperIDs: [keeper.id],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
        )
        rig.harness.deduplicateEngine.clustersToEmit = [group]
        rig.appState.startDeduplicateScan()
        let store = rig.harness.deduplicateSessionStore
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        XCTAssertEqual(store.protectionBlock?.problems, [.protectedFolderMissing(relativePath: "Albums/Best Of")])

        store.acceptSuggestionsForCluster(group)
        rig.appState.commitDeduplicateDecisions()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(rig.harness.deduplicateEngine.commitCallCount, 0, "Nothing is removed until the folder is found")
    }

    /// The person confirmed a plan; the list changed before Clean Up reached the engine (for example
    /// the app came to the front after an edit elsewhere). Nothing is removed, the review is kept,
    /// and the message says to confirm again.
    // AGENTS-INVARIANT: 35
    @MainActor
    func testCommitAfterTheListChangedSinceConfirmationIsRefusedWithAMessage() async throws {
        let rig = try protectedFoldersRig()
        let group = protectedFolderGroup(rig)
        rig.harness.deduplicateEngine.clustersToEmit = [group]
        try rig.saveRules(["Albums/Best Of"])
        rig.appState.startDeduplicateScan()
        let ready = await waitForCondition { rig.harness.deduplicateSessionStore.status == .readyToReview }
        XCTAssertTrue(ready)
        rig.harness.deduplicateSessionStore.acceptSuggestionsForCluster(group)
        rig.harness.deduplicateSessionStore.prepareReviewedCommitPlan()

        try rig.saveRules(["Albums/Best Of", "Albums/Other"])
        rig.appState.commitDeduplicateDecisions()
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(rig.harness.deduplicateEngine.commitCallCount, 0, "No plan nobody confirmed reaches the engine")
        XCTAssertEqual(rig.harness.deduplicateSessionStore.status, .readyToReview)
        XCTAssertFalse(rig.harness.deduplicateSessionStore.reviewedClusters.isEmpty, "The review is kept")
        XCTAssertEqual(rig.appState.transientErrorMessage, ProtectedFoldersCopy.changedBeforeCleanUp)

        // Confirm again: this time the plan matches what was shown.
        rig.appState.transientErrorMessage = nil
        rig.harness.deduplicateSessionStore.prepareReviewedCommitPlan()
        rig.appState.commitDeduplicateDecisions()
        let committed = await waitForCondition { rig.harness.deduplicateEngine.commitCallCount == 1 }
        XCTAssertTrue(committed)
        XCTAssertNil(rig.appState.transientErrorMessage)
    }

    /// The engine's own guard refused a plan that named a protected file. The review is not lost to a
    /// failure screen: it is paused with its groups, and the person is told nothing was moved.
    // AGENTS-INVARIANT: 35
    @MainActor
    func testEngineRefusalKeepsThePausedReviewAndShowsItsMessage() async throws {
        let rig = try protectedFoldersRig()
        let group = protectedFolderGroup(rig)
        rig.harness.deduplicateEngine.clustersToEmit = [group]
        rig.appState.startDeduplicateScan()
        let ready = await waitForCondition { rig.harness.deduplicateSessionStore.status == .readyToReview }
        XCTAssertTrue(ready)
        rig.harness.deduplicateSessionStore.acceptSuggestionsForCluster(group)
        let refusal = DeduplicateProtectionRefusal(itemCount: 1)
        rig.harness.deduplicateEngine.commitError = refusal

        rig.appState.commitDeduplicateDecisions()

        let store = rig.harness.deduplicateSessionStore
        XCTAssertEqual(store.status, .idle, "A refusal is not a failure")
        XCTAssertTrue(store.hasPausedReview)
        XCTAssertFalse(store.clusters.isEmpty)
        XCTAssertEqual(rig.appState.transientErrorMessage, refusal.errorDescription)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testCommitIsRefusedWhileTheProtectionBlockIsSet() async throws {
        let rig = try protectedFoldersRig()
        let group = protectedFolderGroup(rig)
        rig.harness.deduplicateEngine.clustersToEmit = [group]
        try rig.saveRules(["Albums/Best Of", "Gone"])
        rig.appState.startDeduplicateScan()
        let ready = await waitForCondition { rig.harness.deduplicateSessionStore.status == .readyToReview }
        XCTAssertTrue(ready, "A missing protected folder still allows a scan")
        XCTAssertNotNil(rig.harness.deduplicateSessionStore.protectionBlock)
        rig.harness.deduplicateSessionStore.acceptSuggestionsForCluster(group)

        rig.appState.commitDeduplicateDecisions()

        XCTAssertEqual(rig.harness.deduplicateEngine.commitCallCount, 0, "A missing folder pauses removal")
        XCTAssertEqual(rig.harness.deduplicateSessionStore.status, .readyToReview)

        // An unreadable list pauses it too, found by the refresh at the start of the commit.
        try rig.saveRules(["Albums/Best Of"])
        rig.appState.refreshDeduplicateFolderRules()
        XCTAssertNil(rig.harness.deduplicateSessionStore.protectionBlock)
        try rig.writeUnreadableRulesFile()
        rig.appState.commitDeduplicateDecisions()

        XCTAssertEqual(rig.harness.deduplicateEngine.commitCallCount, 0, "An unreadable list pauses removal")
        XCTAssertEqual(rig.harness.deduplicateSessionStore.status, .readyToReview)
        XCTAssertEqual(rig.appState.deduplicateFolderRules.problems, [.unreadable])
    }

    @MainActor
    func testRulesAreRefreshedWhenTheDedupeFolderChanges() async throws {
        let rig = try protectedFoldersRig()
        try rig.saveRules(["Albums/Best Of"])
        rig.appState.refreshDeduplicateFolderRules()
        XCTAssertEqual(rig.appState.deduplicateFolderRules.protectedFolders, [rig.absolutePath("Albums/Best Of")])

        let second = rig.scratch.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: second.appendingPathComponent("Trips"), withIntermediateDirectories: true)
        try rig.rulesStore.save(DeduplicateFolderRules(
            folderPath: second.standardizedFileURL.path,
            protectedRelativePaths: ["Trips"],
            savedAt: Date(timeIntervalSince1970: 1_700_000_000)
        ))

        rig.harness.folderAccessService.nextChosenFolder = second
        await rig.appState.chooseDeduplicateDestinationFolder()
        XCTAssertEqual(
            rig.appState.deduplicateFolderRules.protectedFolders,
            [second.appendingPathComponent("Trips").standardizedFileURL.path],
            "Choosing another folder loads that folder's list"
        )

        rig.appState.useDeduplicateHistoryFolder(DeduplicateFolderHistoryRecord(
            folderPath: rig.root.path,
            lastRunAt: Date(),
            runCount: 1,
            lastDeletedCount: 0,
            lastFailedCount: 0,
            lastBytesReclaimed: 0,
            totalDeletedCount: 0,
            totalFailedCount: 0,
            totalBytesReclaimed: 0,
            lastReceiptPath: nil,
            lastHardDelete: false
        ))
        XCTAssertEqual(rig.appState.deduplicateFolderRules.protectedFolders, [rig.absolutePath("Albums/Best Of")])

        rig.appState.clearDeduplicateDestinationFolder()
        XCTAssertTrue(rig.appState.deduplicateFolderRules.protectedFolders.isEmpty, "No folder, no list")
    }

    @MainActor
    func testAddingAFolderDuringReviewAppliesWithoutARescan() async throws {
        let rig = try protectedFoldersRig()
        let group = protectedFolderGroup(rig)
        rig.harness.deduplicateEngine.clustersToEmit = [group]
        rig.appState.startDeduplicateScan()
        let ready = await waitForCondition { rig.harness.deduplicateSessionStore.status == .readyToReview }
        XCTAssertTrue(ready)
        let store = rig.harness.deduplicateSessionStore
        let copyPath = rig.absolutePath("Albums/Best Of/copy.jpg")
        store.setDecision(.delete, forPath: copyPath)
        XCTAssertEqual(store.decisions.byPath[copyPath], .delete)

        rig.appState.addProtectedFolder(rig.bestOf)

        XCTAssertEqual(store.status, .readyToReview, "Adding a folder never starts a rescan")
        XCTAssertEqual(store.clusters.map(\.id), [group.id])
        XCTAssertTrue(store.isProtected(path: copyPath))
        XCTAssertEqual(store.decisions.byPath[copyPath], .keep, "A Delete choice inside the new folder becomes Keep")
        XCTAssertNil(store.protectionBlock)
        XCTAssertEqual(rig.appState.deduplicateFolderRules.protectedFolders, [rig.absolutePath("Albums/Best Of")])
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testSwitchingOrganizeDestinationDoesNotClearProtectedFoldersOnLiveReview() async throws {
        let rig = try protectedFoldersRig()
        // Shared destination mode: Deduplicate follows Setup's Organize destination.
        rig.harness.preferencesStore.lastDeduplicateDestinationPath = ""
        rig.harness.setupStore.destinationPath = rig.root.path

        let group = protectedFolderGroup(rig)
        rig.harness.deduplicateEngine.clustersToEmit = [group]
        try rig.saveRules(["Albums/Best Of"])
        rig.appState.startDeduplicateScan()
        let ready = await waitForCondition { rig.harness.deduplicateSessionStore.status == .readyToReview }
        XCTAssertTrue(ready)
        let store = rig.harness.deduplicateSessionStore
        let protectedPath = rig.absolutePath("Albums/Best Of/copy.jpg")
        XCTAssertTrue(store.isProtected(path: protectedPath))
        store.acceptSuggestionsForCluster(group)

        // Switch Organize destination to a second folder with no protected folders.
        let second = rig.scratch.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        rig.harness.folderAccessService.nextChosenFolder = second
        await rig.appState.chooseDestinationFolder()

        // Returning to Deduplicate or reactivating the app refreshes rules.
        rig.appState.refreshDeduplicateFolderRules()

        // Either the old FolderA review was reset when destination switched, or its
        // protection stayed intact — it must NEVER keep FolderA's review with cleared protection.
        if store.status == .readyToReview {
            XCTAssertTrue(
                store.isProtected(path: protectedPath),
                "Switching Organize destination must never strip protection from an active Deduplicate review"
            )
        } else {
            XCTAssertEqual(store.status, .idle, "Switching Deduplicate's effective destination should reset a non-committing review")
        }

        // Attempting to commit must never target the protected file.
        rig.appState.commitDeduplicateDecisions()
        let committedPaths = rig.harness.deduplicateEngine.lastCommitPlan?.items.map(\.path) ?? []
        XCTAssertFalse(
            committedPaths.contains(protectedPath),
            "A protected file from FolderA must never reach commit after switching Organize destination"
        )
    }

    /// With no Deduplicate or Organize folder, Deduplicate uses the History folder. A paused review
    /// of it keeps that folder as the session's scan root, and choosing an Organize folder then does
    /// not reset it. Scanning the new folder must still carry the new folder's broken list.
    // AGENTS-INVARIANT: 35
    @MainActor
    func testNewFoldersUnreadableListBlocksRemovalAfterAPausedReviewOfAnotherFolder() async throws {
        let rig = try protectedFoldersRig()
        let store = rig.harness.deduplicateSessionStore
        rig.harness.preferencesStore.lastDeduplicateDestinationPath = ""
        rig.harness.setupStore.destinationPath = ""
        rig.harness.historyStore.setDestinationRoot(rig.root.path)
        XCTAssertEqual(rig.appState.deduplicateDestinationPath, rig.root.path)
        let group = protectedFolderGroup(rig)
        rig.harness.deduplicateEngine.clustersToEmit = [group]
        rig.appState.startDeduplicateScan()
        let firstReady = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(firstReady)
        store.pauseReview()

        let second = rig.scratch.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try rig.writeUnreadableRulesFile(for: second)
        rig.harness.setupStore.destinationPath = second.path
        XCTAssertEqual(rig.appState.deduplicateDestinationPath, second.path)

        rig.appState.startDeduplicateScan()
        let secondReady = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(secondReady)
        XCTAssertEqual(store.protectionBlock?.problems, [.unreadable], "the new folder's unreadable list pauses removal")
        XCTAssertEqual(rig.appState.deduplicateFolderRules.problems, [.unreadable])

        store.acceptSuggestionsForCluster(group)
        rig.appState.commitDeduplicateDecisions()
        XCTAssertEqual(rig.harness.deduplicateEngine.commitCallCount, 0, "nothing is removed while the list cannot be read")
    }

    /// A review held for one folder while the Deduplicate folder points at another: a folder added
    /// during the review goes on the reviewed folder's list and applies to the review at once, and
    /// the card shows that folder's list.
    // AGENTS-INVARIANT: 35
    @MainActor
    func testAddingAFolderDuringAReviewOfAnotherFolderAppliesToThatReview() async throws {
        let rig = try protectedFoldersRig()
        let store = rig.harness.deduplicateSessionStore
        rig.harness.preferencesStore.lastDeduplicateDestinationPath = ""
        rig.harness.setupStore.destinationPath = ""
        rig.harness.historyStore.setDestinationRoot(rig.root.path)
        let group = protectedFolderGroup(rig)
        rig.harness.deduplicateEngine.clustersToEmit = [group]
        rig.appState.startDeduplicateScan()
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        let copyPath = rig.absolutePath("Albums/Best Of/copy.jpg")
        store.setDecision(.delete, forPath: copyPath)

        // The Organize folder changes; the review of the History folder is not reset.
        let second = rig.scratch.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: second.appendingPathComponent("Trips"), withIntermediateDirectories: true)
        try rig.rulesStore.save(DeduplicateFolderRules(
            folderPath: second.standardizedFileURL.path,
            protectedRelativePaths: ["Trips"],
            savedAt: Date(timeIntervalSince1970: 1_700_000_000)
        ))
        rig.harness.setupStore.destinationPath = second.path
        XCTAssertEqual(store.status, .readyToReview)
        XCTAssertEqual(rig.appState.deduplicateDestinationPath, second.path)
        XCTAssertTrue(
            rig.appState.deduplicateFolderRules.protectedFolders.isEmpty,
            "the card shows the reviewed folder's list, not the new folder's"
        )

        rig.appState.addProtectedFolder(rig.bestOf)

        XCTAssertTrue(store.isProtected(path: copyPath))
        XCTAssertEqual(store.decisions.byPath[copyPath], .keep, "a Delete inside the new protected folder becomes Keep")
        XCTAssertEqual(rig.appState.deduplicateFolderRules.protectedFolders, [rig.absolutePath("Albums/Best Of")])
        XCTAssertEqual(rig.appState.deduplicateFolderRulesRootPath, rig.root.path)
        XCTAssertFalse(
            store.currentAppliedProtectedFolders.contains(second.appendingPathComponent("Trips").standardizedFileURL.path),
            "the other folder's list never reaches the review"
        )
        XCTAssertEqual(
            try XCTUnwrap(rig.harness.deduplicateEngine.lastScanConfiguration).destinationPath,
            rig.root.path,
            "the review is still the History folder's"
        )
    }

    /// The reverse of the unreadable-list case: a paused review of a folder that protects
    /// "Albums/Best Of" does not lend that protection, or a block, to a scan of a folder whose list
    /// is empty, so the new folder's files can be removed.
    // AGENTS-INVARIANT: 35
    @MainActor
    func testNewFolderWithAnEmptyListDoesNotInheritTheOldFoldersProtection() async throws {
        let rig = try protectedFoldersRig()
        let store = rig.harness.deduplicateSessionStore
        rig.harness.preferencesStore.lastDeduplicateDestinationPath = ""
        rig.harness.setupStore.destinationPath = ""
        rig.harness.historyStore.setDestinationRoot(rig.root.path)
        try rig.saveRules(["Albums/Best Of", "Gone"])
        let group = protectedFolderGroup(rig)
        rig.harness.deduplicateEngine.clustersToEmit = [group]
        rig.appState.startDeduplicateScan()
        let firstReady = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(firstReady)
        XCTAssertNotNil(store.protectionBlock, "the History folder's list names a missing folder")
        store.pauseReview()

        let second = rig.scratch.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        rig.harness.setupStore.destinationPath = second.path

        rig.appState.startDeduplicateScan()
        let secondReady = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(secondReady)
        XCTAssertNil(store.protectionBlock, "the old folder's missing-folder block does not carry over")
        XCTAssertTrue(rig.appState.deduplicateFolderRules.protectedFolders.isEmpty)
        XCTAssertEqual(rig.harness.deduplicateEngine.lastScanConfiguration?.destinationPath, second.path)
        XCTAssertEqual(rig.harness.deduplicateEngine.lastScanConfiguration?.protectedFolders, [])
        let copyPath = rig.absolutePath("Albums/Best Of/copy.jpg")
        XCTAssertFalse(store.isProtected(path: copyPath))

        store.acceptSuggestionsForCluster(group)
        rig.appState.commitDeduplicateDecisions()
        XCTAssertEqual(rig.harness.deduplicateEngine.commitCallCount, 1, "the new folder's removal is not paused")
    }

    /// The shared Organize folder changes from A to B while a commit in A runs, so A's session is
    /// kept and B's list is set aside. "Scan Again" on B must still carry B's unreadable list, so
    /// nothing is removed in B.
    // AGENTS-INVARIANT: 35
    @MainActor
    func testScanAgainAfterTheOrganizeFolderChangedDuringACommitCarriesTheNewFoldersBlock() async throws {
        let rig = try protectedFoldersRig()
        let store = rig.harness.deduplicateSessionStore
        rig.harness.preferencesStore.lastDeduplicateDestinationPath = ""
        rig.harness.setupStore.destinationPath = rig.root.path
        let group = protectedFolderGroup(rig)
        rig.harness.deduplicateEngine.clustersToEmit = [group]
        rig.harness.deduplicateEngine.commitEvents = [
            .started(totalToDelete: 1),
            .complete(DeduplicateCommitSummary(
                deletedCount: 1, failedCount: 0, bytesReclaimed: 100,
                receiptPath: nil, hardDelete: false
            )),
        ]
        rig.appState.startDeduplicateScan()
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        store.acceptSuggestionsForCluster(group)

        let second = rig.scratch.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try rig.writeUnreadableRulesFile(for: second)
        rig.appState.commitDeduplicateDecisions()
        XCTAssertEqual(store.status, .committing)
        rig.harness.setupStore.destinationPath = second.path
        XCTAssertEqual(store.status, .committing, "a commit is never interrupted by a folder change")
        let committed = await waitForCondition { store.status == .completed }
        XCTAssertTrue(committed)
        XCTAssertEqual(rig.harness.deduplicateEngine.commitCallCount, 1)

        rig.appState.startDeduplicateScan()
        let rescanned = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(rescanned)
        XCTAssertEqual(rig.harness.deduplicateEngine.lastScanConfiguration?.destinationPath, second.path)
        XCTAssertEqual(store.protectionBlock?.problems, [.unreadable], "B's unreadable list pauses removal in B")

        store.acceptSuggestionsForCluster(group)
        rig.appState.commitDeduplicateDecisions()
        XCTAssertEqual(rig.harness.deduplicateEngine.commitCallCount, 1, "nothing in B is removed")
    }

    /// Sets up a paused review of the History folder (rig root, protecting "Albums/Best Of") while
    /// the Organize folder, and so the Deduplicate folder, is "Second" with its own list ("Trips").
    @MainActor
    private func pausedReviewWhileAnotherFolderIsCurrent(_ rig: ProtectedFoldersRig) async throws -> URL {
        rig.harness.preferencesStore.lastDeduplicateDestinationPath = ""
        rig.harness.setupStore.destinationPath = ""
        rig.harness.historyStore.setDestinationRoot(rig.root.path)
        try rig.saveRules(["Albums/Best Of"])
        rig.harness.deduplicateEngine.clustersToEmit = [protectedFolderGroup(rig)]
        rig.appState.startDeduplicateScan()
        let ready = await waitForCondition { rig.harness.deduplicateSessionStore.status == .readyToReview }
        XCTAssertTrue(ready)
        rig.harness.deduplicateSessionStore.pauseReview()

        let second = rig.scratch.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: second.appendingPathComponent("Trips"), withIntermediateDirectories: true)
        try rig.rulesStore.save(DeduplicateFolderRules(
            folderPath: second.standardizedFileURL.path,
            protectedRelativePaths: ["Trips"],
            savedAt: Date(timeIntervalSince1970: 1_700_000_000)
        ))
        rig.harness.setupStore.destinationPath = second.path
        XCTAssertEqual(rig.appState.deduplicateDestinationPath, second.path)
        XCTAssertEqual(rig.appState.deduplicateFolderRulesRootPath, rig.root.path)
        return second
    }

    /// The card lists the reviewed folder's entries relative to that folder, and Remove edits that
    /// folder's list: never the current Deduplicate folder's list.
    @MainActor
    func testCardAndRemoveFollowTheReviewedFolder() async throws {
        let rig = try protectedFoldersRig()
        let second = try await pausedReviewWhileAnotherFolderIsCurrent(rig)
        XCTAssertEqual(rig.model().rows.map(\.relativePath), ["Albums/Best Of"])

        // An entry only the other folder's list has: nothing on either list changes.
        rig.appState.removeProtectedFolder(relativePath: "Trips")
        guard case .loaded(let secondAfterNoop) = rig.rulesStore.load(folderPath: second.path) else {
            return XCTFail("the other folder's list stays readable")
        }
        XCTAssertEqual(secondAfterNoop.protectedRelativePaths, ["Trips"], "the other folder's list is not edited")
        XCTAssertTrue(rig.harness.deduplicateSessionStore.isProtected(path: rig.absolutePath("Albums/Best Of/copy.jpg")))

        rig.appState.removeProtectedFolder(relativePath: "Albums/Best Of")
        // Removing the last entry deletes the list; either way the entry is gone.
        if case .loaded(let rootAfter) = rig.rulesStore.load(folderPath: rig.root.path) {
            XCTAssertFalse(rootAfter.protectedRelativePaths.contains("Albums/Best Of"), "the reviewed folder's entry is removed")
        }
        XCTAssertTrue(rig.model().rows.isEmpty)
        XCTAssertFalse(rig.harness.deduplicateSessionStore.isProtected(path: rig.absolutePath("Albums/Best Of/copy.jpg")))
        guard case .loaded(let secondAfter) = rig.rulesStore.load(folderPath: second.path) else {
            return XCTFail("the other folder's list stays readable")
        }
        XCTAssertEqual(secondAfter.protectedRelativePaths, ["Trips"])
    }

    /// Start a New List deletes the reviewed folder's unreadable list, and leaves a readable list of
    /// the current Deduplicate folder alone. With the reviewed folder's list readable, it does nothing.
    @MainActor
    func testResetFollowsTheReviewedFolder() async throws {
        let rig = try protectedFoldersRig()
        let second = try await pausedReviewWhileAnotherFolderIsCurrent(rig)

        rig.appState.resetProtectedFolders()
        guard case .loaded = rig.rulesStore.load(folderPath: rig.root.path) else {
            return XCTFail("a readable list of the reviewed folder is never reset")
        }

        try rig.writeUnreadableRulesFile()
        rig.appState.resetProtectedFolders()
        if case .unreadable = rig.rulesStore.load(folderPath: rig.root.path) {
            XCTFail("the reviewed folder's unreadable list is removed")
        }
        guard case .loaded(let secondAfter) = rig.rulesStore.load(folderPath: second.path) else {
            return XCTFail("the other folder's list is untouched")
        }
        XCTAssertEqual(secondAfter.protectedRelativePaths, ["Trips"])
    }

    // AGENTS-INVARIANT: 19
    @MainActor
    func testHealthCardPreviewActionDuringActiveTransferDoesNotTeardownTransfer() async throws {
        let harness = AppStateHarness()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CF04-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("Source", isDirectory: true)
        let destination = root.appendingPathComponent("Dest", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let appState = harness.makeAppState(performInitialBootstrap: false)
        harness.setupStore.sourcePath = source.path
        harness.setupStore.destinationPath = destination.path

        let transferConfig = RunConfiguration(
            mode: .transfer,
            sourcePath: source.path,
            destinationPath: destination.path
        )
        let preflight = RunPreflight(
            configuration: transferConfig,
            resolvedSourcePath: source.path,
            resolvedDestinationPath: destination.path
        )
        harness.engine.preflightResult = .success(preflight)
        harness.engine.startMode = .pending

        var scopeClosedCount = 0
        let transferScope = SecurityScopedFolderAccess(onClose: { _ in
            scopeClosedCount += 1
        })
        await harness.runSessionStore.requestRun(
            mode: .transfer,
            configuration: transferConfig,
            securityScope: transferScope
        )
        harness.runSessionStore.confirmPrompt()
        let started = await waitForCondition { harness.engine.pendingContinuation != nil }
        XCTAssertTrue(started)

        appState.performLibraryHealthAction(.runPreview)
        await appState.startPreview()
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(harness.engine.cancelCallCount, 0, "Health card / startPreview must not cancel active transfer")
        XCTAssertEqual(harness.engine.startConfigurations.count, 1)
        XCTAssertEqual(harness.runSessionStore.status, .running)
        XCTAssertEqual(harness.runSessionStore.currentMode, .transfer)
        XCTAssertEqual(scopeClosedCount, 0, "Active transfer security scope must remain open")
    }

    // CF-37: refreshLibraryHealth() must acquire destination security scope before scanning.
    @MainActor
    func testRefreshLibraryHealthAcquiresDestinationSecurityScope() async throws {
        let harness = AppStateHarness()
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("HealthScope-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: destination) }

        let appState = harness.makeAppState(performInitialBootstrap: false)
        harness.setupStore.destinationPath = destination.path
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.destination", path: destination.path, data: Data([0x02]))
        )
        harness.folderAccessService.scopedAccessRequests = []

        await appState.refreshLibraryHealth()

        XCTAssertFalse(
            harness.folderAccessService.scopedAccessRequests.isEmpty,
            "refreshLibraryHealth() must acquire destination security scope"
        )
        XCTAssertTrue(
            harness.folderAccessService.openScopedAccessKeys.isEmpty,
            "refreshLibraryHealth() must close its security scope when done"
        )
    }

    // CF-25: Production AppState launch must restore bookmarks during bootstrap.
    @MainActor
    func testProductionAppStateRestoresBookmarksDuringBootstrap() {
        XCTAssertTrue(AppState.productionRestoresBookmarksDuringBootstrap)
    }

    // CF-28: reorganizeDestination must prefer setupStore.destinationPath over
    // historyStore.destinationRoot (which may hold a dedicated Deduplicate folder).
    @MainActor
    func testReorganizeDestinationPrefersOrganizeDestinationOverHistoryRoot() async throws {
        let harness = AppStateHarness()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReorgTarget-\(UUID().uuidString)", isDirectory: true)
        let organizeDest = root.appendingPathComponent("OrganizeDest", isDirectory: true)
        let dedupeDest = root.appendingPathComponent("DedupeDest", isDirectory: true)
        try FileManager.default.createDirectory(at: organizeDest, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dedupeDest, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let appState = harness.makeAppState(performInitialBootstrap: false)
        harness.setupStore.destinationPath = organizeDest.path
        harness.historyStore.setDestinationRoot(dedupeDest.path)
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.destination", path: organizeDest.path, data: Data([0x01]))
        )
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "deduplicate.destination", path: dedupeDest.path, data: Data([0x02]))
        )
        harness.folderAccessService.scopedAccessRequests = []

        XCTAssertEqual(appState.reorganizeTargetDestinationPath, organizeDest.path)
        appState.reorganizeDestination(targetStructure: .yyyyMM)

        let requestedKeys = harness.folderAccessService.scopedAccessRequests.first ?? []
        XCTAssertTrue(
            requestedKeys.contains("manual.destination"),
            "reorganizeDestination must target Organize destination, got \(requestedKeys)"
        )
        XCTAssertFalse(
            requestedKeys.contains("deduplicate.destination"),
            "reorganizeDestination must not target historyStore.destinationRoot when Organize destination is set"
        )
    }

    // CF-31: Mutating Setup source folders during an active staged run must not
    // delete the live staging directory or alter the running source configuration.
    @MainActor
    func testAddingOrDroppingFoldersDuringActiveStagedRunPreservesStagingDirectory() async throws {
        let harness = AppStateHarness()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("StagedRunGuard-\(UUID().uuidString)", isDirectory: true)
        let folderA = root.appendingPathComponent("A", isDirectory: true)
        let folderB = root.appendingPathComponent("B", isDirectory: true)
        let folderC = root.appendingPathComponent("C", isDirectory: true)
        let dest = root.appendingPathComponent("Dest", isDirectory: true)
        for dir in [folderA, folderB, folderC, dest] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let appState = harness.makeAppState(performInitialBootstrap: false)
        harness.setupStore.destinationPath = dest.path
        await appState.addSourceItems([folderA, folderB])
        let stagedPath = harness.setupStore.sourcePath
        XCTAssertTrue(DroppedItemStager.isStagingPath(stagedPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagedPath))

        let config = RunConfiguration(mode: .transfer, sourcePath: stagedPath, destinationPath: dest.path)
        harness.engine.preflightResult = .success(
            RunPreflight(configuration: config, resolvedSourcePath: stagedPath, resolvedDestinationPath: dest.path)
        )
        harness.engine.startMode = .pending
        await harness.runSessionStore.requestRun(mode: .transfer, configuration: config)
        harness.runSessionStore.confirmPrompt()
        let running = await waitForCondition { harness.engine.pendingContinuation != nil }
        XCTAssertTrue(running)

        await appState.addSourceItems([folderC])
        await appState.applyDrop(urls: [folderC])
        await appState.selectSourceFolder(folderC)
        await appState.removeSourceItem(folderA)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: stagedPath),
            "Active staging directory must not be deleted while a run is in progress"
        )
        XCTAssertEqual(harness.setupStore.sourcePath, stagedPath)
        XCTAssertEqual(harness.setupStore.sourceItems.count, 2)
    }

    // CF-31: History's "Use as source again" and saving or deleting a profile
    // are Setup changes too, so they wait for an active run to end.
    @MainActor
    func testHistorySourceReuseAndProfileEditsWaitForActiveRun() async throws {
        let harness = AppStateHarness()
        harness.repository.profiles = [
            Profile(name: "travel", sourcePath: "/tmp/cf31-profile-src", destinationPath: "/tmp/cf31-profile-dest")
        ]
        let appState = harness.makeAppState(performInitialBootstrap: false)
        appState.refreshProfiles()
        harness.setupStore.sourcePath = "/tmp/cf31-src"
        harness.setupStore.destinationPath = "/tmp/cf31-dest"

        let config = RunConfiguration(mode: .transfer, sourcePath: "/tmp/cf31-src", destinationPath: "/tmp/cf31-dest")
        harness.engine.preflightResult = .success(
            RunPreflight(configuration: config, resolvedSourcePath: "/tmp/cf31-src", resolvedDestinationPath: "/tmp/cf31-dest")
        )
        harness.engine.startMode = .pending
        await harness.runSessionStore.requestRun(mode: .transfer, configuration: config)
        harness.runSessionStore.confirmPrompt()
        let running = await waitForCondition { harness.engine.pendingContinuation != nil }
        XCTAssertTrue(running)

        let record = TransferredSourceRecord(
            sourcePath: "/Volumes/OldCard",
            firstTransferredAt: Date(),
            lastTransferredAt: Date(),
            runCount: 1,
            lastCopiedCount: 1,
            totalCopiedCount: 1
        )
        await appState.useHistoricalSource(record)
        harness.setupStore.newProfileName = "midrun"
        appState.saveCurrentPathsAsProfile()
        appState.deleteProfile(named: "travel")

        XCTAssertEqual(harness.setupStore.sourcePath, "/tmp/cf31-src")
        XCTAssertEqual(harness.setupStore.destinationPath, "/tmp/cf31-dest")
        XCTAssertTrue(harness.repository.savedProfiles.isEmpty)
        XCTAssertTrue(harness.repository.deletedProfileNames.isEmpty)
        XCTAssertEqual(harness.setupStore.newProfileName, "midrun")
    }

    // CF-30: Settings layout/suggestion changes must mark a ready preview stale;
    // Setup folder/profile changes must reset a ready preview back to .idle.
    @MainActor
    func testSettingsAndSetupChangesInvalidateReadyPreview() async throws {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)
        harness.setupStore.sourcePath = "/tmp/sourceA"
        harness.setupStore.destinationPath = "/tmp/destA"

        await appState.startPreview()
        let ready = await waitForCondition { harness.runSessionStore.status == .dryRunFinished }
        XCTAssertTrue(ready)
        XCTAssertFalse(appState.previewReviewStore.isStale)

        // 1. Settings layout change marks preview stale without clearing it.
        harness.preferencesStore.folderStructure = .yyyy
        XCTAssertEqual(harness.runSessionStore.status, .dryRunFinished)
        XCTAssertTrue(
            appState.previewReviewStore.isStale,
            "Changing folderStructure in Settings must mark a ready preview stale"
        )

        // 2. Setup destination change resets a ready preview back to .idle.
        harness.setupStore.destinationPath = "/tmp/destB"
        XCTAssertEqual(
            harness.runSessionStore.status,
            .idle,
            "Changing Setup destination must reset a ready preview back to .idle"
        )
        XCTAssertFalse(appState.previewReviewStore.isStale)
    }

    // CF-30 negative: re-assigning unchanged Setup values (Refresh Profiles
    // re-selects the active profile this way) must not discard a ready preview.
    @MainActor
    func testReassigningUnchangedSetupValuesKeepsReadyPreview() async throws {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)
        harness.setupStore.sourcePath = "/tmp/sourceA"
        harness.setupStore.destinationPath = "/tmp/destA"

        await appState.startPreview()
        let ready = await waitForCondition { harness.runSessionStore.status == .dryRunFinished }
        XCTAssertTrue(ready)

        harness.setupStore.sourcePath = "/tmp/sourceA"
        harness.setupStore.destinationPath = "/tmp/destA"
        harness.setupStore.selectedProfileName = harness.setupStore.selectedProfileName
        harness.preferencesStore.folderStructure = harness.preferencesStore.folderStructure

        XCTAssertEqual(harness.runSessionStore.status, .dryRunFinished)
        XCTAssertFalse(appState.previewReviewStore.isStale)
    }

    // CF-30: ⌘↩ Start Copying menu command must require a ready, non-stale preview.
    @MainActor
    func testStartCopyingCommandRequiresReadyNonStalePreview() {
        XCTAssertFalse(AppCommands.canStartCopyingCommand(
            isOrganizeSelected: true,
            canStartRun: true,
            runStatus: .idle,
            isRunning: false,
            isCancelling: false,
            previewIsStale: false, plannedCount: 3
        ))
        XCTAssertFalse(AppCommands.canStartCopyingCommand(
            isOrganizeSelected: true,
            canStartRun: true,
            runStatus: .dryRunFinished,
            isRunning: false,
            isCancelling: false,
            previewIsStale: true, plannedCount: 3
        ))
        XCTAssertFalse(AppCommands.canStartCopyingCommand(
            isOrganizeSelected: false,
            canStartRun: true,
            runStatus: .dryRunFinished,
            isRunning: false,
            isCancelling: false,
            previewIsStale: false, plannedCount: 3
        ))
        XCTAssertTrue(AppCommands.canStartCopyingCommand(
            isOrganizeSelected: true,
            canStartRun: true,
            runStatus: .dryRunFinished,
            isRunning: false,
            isCancelling: false,
            previewIsStale: false, plannedCount: 3
        ))
    }

    /// chronoframe-planning#89: the menu command and the Start Copying button
    /// are on in the same cases, so neither starts a copy of nothing.
    @MainActor
    func testStartCopyingMenuAndButtonAgree() {
        for planned in [0, 3] {
            for canStart in [true, false] {
                for stale in [true, false] {
                    let model = RunWorkspaceModel(context: RunWorkspaceContext(
                        status: .dryRunFinished, currentMode: .preview, currentTaskTitle: "", currentPhase: nil,
                        progress: 1, metrics: RunMetrics(plannedCount: planned), summary: nil, lastErrorMessage: nil,
                        warningCount: 0, errorCount: 0, issueCount: 0, logEntries: [],
                        historyDestinationRoot: "", currentSourceRoot: "",
                        canStartRun: canStart, previewReviewIsStale: stale
                    ))
                    let menu = AppCommands.canStartCopyingCommand(
                        isOrganizeSelected: true, canStartRun: canStart, runStatus: .dryRunFinished,
                        isRunning: false, isCancelling: false, previewIsStale: stale, plannedCount: planned
                    )
                    XCTAssertEqual(menu, model.canStartTransferFromPreview, "planned \(planned) start \(canStart) stale \(stale)")
                    XCTAssertEqual(menu, planned > 0 && canStart && !stale)
                }
            }
        }
    }

    /// chronoframe-planning#99: a pending import brings its own source, so the
    /// menu command is on with nothing chosen in Setup.
    @MainActor
    func testStartCopyingMenuIsOnForPendingImportsWithoutASetupSource() async throws {
        let planned = RunSummary(
            status: .dryRunFinished, title: "Preview complete",
            metrics: RunMetrics(plannedCount: 1), artifacts: RunArtifactPaths()
        )
        let photos = AppStateHarness()
        photos.engine.startMode = .events([.complete(planned)])
        let (photosState, _) = try await pendingPhotosPreview(photos)
        XCTAssertEqual(photos.setupStore.sourcePath, "")
        XCTAssertFalse(photosState.canStartSetupRun)
        photosState.selection = .organize
        XCTAssertTrue(AppCommands.canStartCopyingCommand(for: photosState))

        let watched = AppStateHarness()
        watched.engine.startMode = .events([.complete(planned)])
        let watchedState = try await pendingWatchedPreview(watched, sourceURL: makeTemporaryFolder("Watched"))
        XCTAssertEqual(watched.setupStore.sourcePath, "")
        XCTAssertFalse(watchedState.canStartSetupRun)
        watchedState.selection = .organize
        XCTAssertTrue(AppCommands.canStartCopyingCommand(for: watchedState))
    }

    // CF-54b: PreviewReviewPanel.syncedEventName must return "" when acceptedEventName
    // and eventSuggestion are nil (so undoing an event name clears the field).
    @MainActor
    func testPreviewReviewRowSyncedEventNameClearsUndoneValue() {
        let undoneItem = PreviewReviewItem(
            sourcePath: "/src/IMG_1.JPG",
            identityRawValue: "10_abc",
            resolvedDate: Date(timeIntervalSince1970: 1_000_000),
            dateSource: .photoMetadata,
            dateConfidence: .high,
            plannedDestinationPath: nil,
            status: .ready,
            issues: [],
            eventSuggestion: nil,
            acceptedEventName: nil
        )
        XCTAssertEqual(PreviewReviewPanel.syncedEventName(for: undoneItem), "")

        var acceptedItem = undoneItem
        acceptedItem.acceptedEventName = "Road Trip"
        XCTAssertEqual(PreviewReviewPanel.syncedEventName(for: acceptedItem), "Road Trip")

        // An undo (event name changed in the store) clears unsaved text.
        XCTAssertEqual(
            PreviewReviewPanel.resyncedEventName(current: "Road Trip", from: acceptedItem, to: undoneItem),
            ""
        )
        // An unrelated change (a new date) keeps text the person is still typing.
        var redatedItem = undoneItem
        redatedItem.resolvedDate = Date(timeIntervalSince1970: 2_000_000)
        XCTAssertEqual(
            PreviewReviewPanel.resyncedEventName(current: "Half-typed", from: undoneItem, to: redatedItem),
            "Half-typed"
        )
    }

    // CF-47: Toolbar Stop and Organize → Stop must cancel an active Organize run
    // even when the user is currently viewing Deduplicate or Verify.
    @MainActor
    func testToolbarAndOrganizeMenuStopCancelOrganizeRunRegardlessOfActiveSidebarTab() async throws {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"

        let config = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: "/tmp/destination")
        harness.engine.preflightResult = .success(
            RunPreflight(configuration: config, resolvedSourcePath: "/tmp/source", resolvedDestinationPath: "/tmp/destination")
        )
        harness.engine.startMode = .pending

        // 1. Toolbar Stop while viewing Deduplicate.
        await harness.runSessionStore.requestRun(mode: .transfer, configuration: config)
        harness.runSessionStore.confirmPrompt()
        let firstRunning = await waitForCondition { harness.engine.pendingContinuation != nil }
        XCTAssertTrue(firstRunning)

        appState.selection = .deduplicate
        RootSplitView.stopOrganizeRun(for: appState)
        XCTAssertEqual(harness.engine.cancelCallCount, 1, "Toolbar Stop must cancel Organize run from Deduplicate tab")
        XCTAssertTrue(harness.runSessionStore.isCancelling)
        let firstStopped = await waitForCondition { !harness.runSessionStore.isRunning }
        XCTAssertTrue(firstStopped)

        // 2. Organize → Stop menu command while viewing Verify.
        harness.engine.startMode = .pending
        await harness.runSessionStore.requestRun(mode: .transfer, configuration: config)
        harness.runSessionStore.confirmPrompt()
        let secondRunning = await waitForCondition { harness.engine.pendingContinuation != nil }
        XCTAssertTrue(secondRunning)

        appState.selection = .verify
        let cancelsBeforeSecondStop = harness.engine.cancelCallCount
        AppCommands.stopOrganizeRun(for: appState)
        XCTAssertEqual(
            harness.engine.cancelCallCount,
            cancelsBeforeSecondStop + 1,
            "Organize → Stop must cancel Organize run from Verify tab"
        )
        XCTAssertTrue(harness.runSessionStore.isCancelling)
    }

    // CF-28 fallback & negative: falls back to historyStore.destinationRoot when
    // setupStore.destinationPath is empty, and refuses when both are empty.
    @MainActor
    func testReorganizeTargetFallsBackToHistoryAndRefusesWhenEmpty() {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)

        // Negative: empty Setup & History refuses with transient error.
        XCTAssertEqual(appState.reorganizeTargetDestinationPath, "")
        appState.reorganizeDestination(targetStructure: .yyyyMM)
        XCTAssertNotNil(appState.transientErrorMessage)
        XCTAssertEqual(harness.runSessionStore.status, .idle)

        // Fallback: when Setup destination is empty, uses History destination.
        harness.historyStore.setDestinationRoot("/tmp/history-fallback")
        XCTAssertEqual(appState.reorganizeTargetDestinationPath, "/tmp/history-fallback")
    }

    // CF-30 negative & additional triggers: smartEventSuggestionsEnabled marks stale,
    // sourcePath resets to idle, startTransfer refuses while stale, and non-preview
    // states (.idle / .finished) are not clobbered by Settings/Setup changes.
    @MainActor
    func testPreviewInvalidationNegativeAndAdditionalTriggers() async {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)
        harness.setupStore.sourcePath = "/tmp/sourceA"
        harness.setupStore.destinationPath = "/tmp/destA"

        // Negative: changing layout while .idle must not mark previewReviewStore stale.
        harness.preferencesStore.folderStructure = .yyyy
        XCTAssertFalse(appState.previewReviewStore.isStale)
        XCTAssertEqual(harness.runSessionStore.status, .idle)

        // Positive: smartEventSuggestionsEnabled change marks ready preview stale
        // and blocks startTransfer().
        await appState.startPreview()
        let ready1 = await waitForCondition { harness.runSessionStore.status == .dryRunFinished }
        XCTAssertTrue(ready1)
        harness.preferencesStore.smartEventSuggestionsEnabled.toggle()
        XCTAssertTrue(appState.previewReviewStore.isStale)

        let preflightCountBefore = harness.engine.preflightConfigurations.count
        await appState.startTransfer()
        XCTAssertEqual(
            harness.engine.preflightConfigurations.count,
            preflightCountBefore,
            "startTransfer() must refuse when previewReviewStore.isStale is true"
        )
        XCTAssertNotNil(appState.transientErrorMessage)

        // Positive: changing sourcePath resets a ready preview to .idle.
        harness.setupStore.sourcePath = "/tmp/sourceB"
        XCTAssertEqual(harness.runSessionStore.status, .idle)

        // Negative: AppCommands.canStartCopyingCommand rejects isRunning, isCancelling,
        // !canStartRun, and .finished status.
        XCTAssertFalse(AppCommands.canStartCopyingCommand(
            isOrganizeSelected: true, canStartRun: true, runStatus: .dryRunFinished,
            isRunning: true, isCancelling: false, previewIsStale: false, plannedCount: 3
        ))
        XCTAssertFalse(AppCommands.canStartCopyingCommand(
            isOrganizeSelected: true, canStartRun: true, runStatus: .dryRunFinished,
            isRunning: false, isCancelling: true, previewIsStale: false, plannedCount: 3
        ))
        XCTAssertFalse(AppCommands.canStartCopyingCommand(
            isOrganizeSelected: true, canStartRun: false, runStatus: .dryRunFinished,
            isRunning: false, isCancelling: false, previewIsStale: false, plannedCount: 3
        ))
        XCTAssertFalse(AppCommands.canStartCopyingCommand(
            isOrganizeSelected: true, canStartRun: true, runStatus: .finished,
            isRunning: false, isCancelling: false, previewIsStale: false, plannedCount: 3
        ))
    }

    // CF-31 positive after run finishes: once the active run completes, Setup
    // folder mutations resume working normally.
    @MainActor
    func testSetupFolderMutationsWorkAgainOnceRunFinishes() async throws {
        let harness = AppStateHarness()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("StagedRunResume-\(UUID().uuidString)", isDirectory: true)
        let folderA = root.appendingPathComponent("A", isDirectory: true)
        let folderB = root.appendingPathComponent("B", isDirectory: true)
        let dest = root.appendingPathComponent("Dest", isDirectory: true)
        for dir in [folderA, folderB, dest] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let appState = harness.makeAppState(performInitialBootstrap: false)
        harness.setupStore.destinationPath = dest.path
        await appState.addSourceItems([folderA])
        XCTAssertEqual(harness.setupStore.sourceItems.count, 1)

        // Run completes normally, then adding folderB must succeed.
        await appState.startPreview()
        let finished = await waitForCondition { !harness.runSessionStore.isRunning }
        XCTAssertTrue(finished)

        await appState.addSourceItems([folderB])
        XCTAssertEqual(harness.setupStore.sourceItems.count, 2)
    }

    // CF-37 negative: refreshLibraryHealth with empty destination requests no scope.
    @MainActor
    func testRefreshLibraryHealthWithEmptyDestinationAcquiresNoScope() async {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)
        harness.setupStore.destinationPath = ""
        harness.folderAccessService.scopedAccessRequests = []

        await appState.refreshLibraryHealth()

        XCTAssertTrue(harness.folderAccessService.scopedAccessRequests.isEmpty)
        XCTAssertTrue(harness.folderAccessService.openScopedAccessKeys.isEmpty)
    }

    /// With no destination there is nothing to check: no scan, no time, and an
    /// older result for another folder is not shown (chronoframe-planning#164).
    @MainActor
    func testHealthWithoutADestinationRunsNoCheck() async throws {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)
        harness.setupStore.destinationPath = ""
        XCTAssertEqual(harness.historyStore.destinationRoot, "")

        await appState.refreshLibraryHealth()
        XCTAssertNil(appState.libraryHealthStore.summary)
        XCTAssertFalse(HealthDashboardView(appState: appState).hasDestination)

        let destination = try makeTemporaryFolder("Library")
        harness.setupStore.destinationPath = destination.path
        await appState.refreshLibraryHealth()
        XCTAssertNotNil(HealthDashboardView(appState: appState).shownSummary)
        XCTAssertTrue(HealthDashboardView(appState: appState).hasDestination)

        harness.setupStore.destinationPath = ""
        XCTAssertEqual(harness.historyStore.destinationRoot, "")
        XCTAssertNil(HealthDashboardView(appState: appState).shownSummary)
        XCTAssertEqual(HealthDashboardView(appState: appState).lastCheckSummary, "Not checked yet")
    }

    // CF-47 negative: stopping Organize when idle is a safe no-op and does not
    // touch Deduplicate when viewing the Deduplicate tab.
    @MainActor
    func testStopOrganizeRunWhenIdleIsSafeNoOp() {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)
        appState.selection = .deduplicate
        let cancelsBefore = harness.engine.cancelCallCount

        RootSplitView.stopOrganizeRun(for: appState)
        AppCommands.stopOrganizeRun(for: appState)

        XCTAssertEqual(harness.runSessionStore.status, .idle)
        XCTAssertFalse(harness.runSessionStore.isCancelling)
        XCTAssertGreaterThanOrEqual(harness.engine.cancelCallCount, cancelsBefore)
    }

    // CF-54b positive: when acceptedEventName is nil but an eventSuggestion is
    // present, syncedEventName returns the suggested name.
    @MainActor
    func testPreviewReviewRowSyncedEventNameFallsBackToSuggestionBeforeEmpty() {
        let suggested = PreviewReviewItem(
            sourcePath: "/src/IMG_2.JPG",
            identityRawValue: "20_def",
            resolvedDate: Date(timeIntervalSince1970: 1_000_000),
            dateSource: .photoMetadata,
            dateConfidence: .high,
            plannedDestinationPath: nil,
            status: .ready,
            issues: [],
            eventSuggestion: EventSuggestion(
                groupID: "g1",
                suggestedName: "Beach Day",
                source: .sourceFolder,
                confidence: .medium
            ),
            acceptedEventName: nil
        )
        XCTAssertEqual(PreviewReviewPanel.syncedEventName(for: suggested), "Beach Day")
    }

}

/// Plays one canned run and records every revert it is asked for.
@MainActor
private final class UndoRecordingEngine: OrganizerEngine {
    var preflightResult = RunPreflight(
        configuration: RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: "/tmp/destination"),
        resolvedSourcePath: "/tmp/source",
        resolvedDestinationPath: "/tmp/destination"
    )
    var startEvents: [RunEvent] = []
    var revertEvents: [RunEvent] = []
    private(set) var revertRequests: [(receiptURL: URL, destinationRoot: String)] = []
    private let lockRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("UndoRecordingEngine-\(UUID().uuidString)", isDirectory: true)

    func preflight(_ configuration: RunConfiguration) async throws -> RunPreflight { preflightResult }

    func prepare(_ configuration: RunConfiguration) async throws -> PreparedRun {
        let lease = try DestinationOperationLock.acquire(
            destinationRoot: lockRoot,
            surface: "test",
            operation: configuration.mode.rawValue
        )
        return PreparedRun(preflight: preflightResult, lease: lease)
    }

    func start(_ configuration: RunConfiguration) throws -> AsyncThrowingStream<RunEvent, Error> {
        stream(startEvents)
    }

    func resume(_ configuration: RunConfiguration) throws -> AsyncThrowingStream<RunEvent, Error> {
        stream(startEvents)
    }

    func cancelCurrentRun() {}

    func revert(receiptURL: URL, destinationRoot: String) throws -> AsyncThrowingStream<RunEvent, Error> {
        revertRequests.append((receiptURL: receiptURL, destinationRoot: destinationRoot))
        return stream(revertEvents)
    }

    private func stream(_ events: [RunEvent]) -> AsyncThrowingStream<RunEvent, Error> {
        AsyncThrowingStream { continuation in
            Task { @MainActor in
                for event in events { continuation.yield(event) }
                continuation.finish()
            }
        }
    }
}

private final class RecordingDedupeSnapshotStore: DeduplicateReviewSnapshotStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var saved: [DeduplicateReviewSnapshot] = []

    var saveCount: Int {
        lock.lock(); defer { lock.unlock() }
        return saved.count
    }

    func load(folderPath: String) -> DeduplicateReviewSnapshot? { nil }

    func save(_ snapshot: DeduplicateReviewSnapshot) throws {
        lock.lock(); defer { lock.unlock() }
        saved.append(snapshot)
    }

    func remove(folderPath: String) {}
}

/// Records which security scopes are open each time the app reads the protected-folder list.
private final class ScopeObservingRulesStore: DeduplicateFolderRulesStoring, @unchecked Sendable {
    private let base: DeduplicateFolderRulesFileStore
    private let openScopes: () -> [[String]]
    private(set) var openScopesAtLoad: [[[String]]] = []
    private(set) var openScopesAtSave: [[[String]]] = []
    private(set) var openScopesAtRemove: [[[String]]] = []

    init(base: DeduplicateFolderRulesFileStore, openScopes: @escaping () -> [[String]]) {
        self.base = base
        self.openScopes = openScopes
    }

    func load(folderPath: String) -> DeduplicateFolderRulesLoad {
        openScopesAtLoad.append(openScopes())
        return base.load(folderPath: folderPath)
    }

    func save(_ rules: DeduplicateFolderRules) throws {
        openScopesAtSave.append(openScopes())
        try base.save(rules)
    }

    func remove(folderPath: String) {
        openScopesAtRemove.append(openScopes())
        base.remove(folderPath: folderPath)
    }
}

/// Two chosen folders, staged as one source the way Setup stages several.
@MainActor
private struct StagedClockPreview {
    let directory: URL
    let folders: [URL]
    let stagingDirectory: URL
    let artifact: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateBatchStaged-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        directory = base.resolvingSymlinksInPath()
        folders = ["A", "B"].map { [directory] in directory.appendingPathComponent($0, isDirectory: true) }
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        stagingDirectory = try DroppedItemStager(stagingRoot: directory.appendingPathComponent("drops"))
            .stage(urls: folders)
            .sourceDirectory
        artifact = directory.appendingPathComponent("preview_review_test.jsonl")
        try Data().write(to: artifact)
    }

    func load(into store: PreviewReviewStore) async {
        await store.load(
            artifactPath: artifact.path,
            destinationRoot: directory.path,
            sourceRoot: stagingDirectory.path,
            folderStructure: .yyyyMMDD,
            sourceFolders: folders.map(\.path)
        )
    }

    /// The folder is there, but opening it is refused, as the sandbox does.
    func deny(_ folder: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
    }

    func remove() {
        for folder in folders {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
private final class BatchClockAccessAnswer {
    var hasArrived = false
    var isBlocked = false
}

/// Not readable before its bookmark is opened, then silent.
private actor ShareThatStopsOnceOpened {
    private var asked: Set<String> = []
    private let gate = Gate()

    func canOpen(_ path: String) async -> Bool {
        if asked.insert(path).inserted { return false }
        await gate.wait()
        return true
    }

    func wake() async {
        await gate.open()
    }
}
