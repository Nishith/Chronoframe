#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import XCTest
@testable import ChronoframeApp

final class SetupCoordinatorTests: XCTestCase {
    @MainActor
    func testChooseFoldersUpdatesManualPathsBookmarksAndHistory() async throws {
        // The picker now feeds the folder list, which checks that each folder
        // exists, so this uses real temporary folders.
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let sourceURL = try fixture.makeFolder("Card")
        let destinationURL = URL(fileURLWithPath: "/Volumes/Archive")
        let harness = fixture.harness

        harness.folderAccessService.nextChosenFolders = [sourceURL]
        await fixture.coordinator.chooseSourceFolder()

        XCTAssertNil(fixture.errors.last)
        XCTAssertEqual(harness.setupStore.sourcePath, sourceURL.path)
        XCTAssertEqual(harness.preferencesStore.lastManualSourcePath, sourceURL.path)
        XCTAssertEqual(harness.preferencesStore.bookmark(for: "manual.source")?.path, sourceURL.path)

        harness.folderAccessService.nextChosenFolder = destinationURL
        await fixture.coordinator.chooseDestinationFolder()

        XCTAssertEqual(harness.setupStore.destinationPath, destinationURL.path)
        XCTAssertEqual(harness.preferencesStore.lastManualDestinationPath, destinationURL.path)
        XCTAssertEqual(harness.preferencesStore.bookmark(for: "manual.destination")?.path, destinationURL.path)
        XCTAssertEqual(harness.historyStore.destinationRoot, destinationURL.path)
    }

    /// chronoframe-planning#91: a first-time user often has no destination
    /// folder yet, so only that panel offers New Folder.
    @MainActor
    func testOnlyTheDestinationPanelOffersNewFolder() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let service = fixture.harness.folderAccessService

        await fixture.coordinator.chooseSourceFolder()
        _ = await fixture.coordinator.chooseSourceFolder(openingAt: nil)
        XCTAssertEqual(service.destinationPanelPrompts, [])

        await fixture.coordinator.chooseDestinationFolder()
        XCTAssertEqual(service.destinationPanelPrompts, ["Choose Destination Folder"])
    }

    @MainActor
    func testChooseSourceFolderOpeningAtSelectsThatFolder() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let chosen = try fixture.makeFolder("Pictures Pick")
        let startingPlace = URL(fileURLWithPath: "/Users/someone/Pictures", isDirectory: true)
        let harness = fixture.harness

        harness.folderAccessService.nextChosenFolder = chosen
        let didChoose = await fixture.coordinator.chooseSourceFolder(openingAt: startingPlace)

        XCTAssertTrue(didChoose)
        XCTAssertNil(fixture.errors.last)
        XCTAssertEqual(harness.folderAccessService.openingAtCalls.count, 1)
        XCTAssertEqual(harness.folderAccessService.openingAtCalls.first?.directory, startingPlace)
        XCTAssertEqual(harness.folderAccessService.openingAtCalls.first?.prompt, "Choose This Folder")
        XCTAssertEqual(harness.setupStore.sourcePath, chosen.path)
        XCTAssertEqual(harness.setupStore.sourceItems, [chosen])
        XCTAssertEqual(harness.preferencesStore.lastManualSourcePath, chosen.path)
        XCTAssertEqual(harness.preferencesStore.bookmark(for: "manual.source")?.path, chosen.path)

        // No starting place: the default start, through the single-folder picker.
        let other = try fixture.makeFolder("Somewhere Else")
        harness.folderAccessService.nextChosenFolder = other
        let didChooseOther = await fixture.coordinator.chooseSourceFolder(openingAt: nil)

        XCTAssertTrue(didChooseOther)
        XCTAssertEqual(harness.folderAccessService.openingAtCalls.count, 1)
        XCTAssertNil(harness.folderAccessService.chooseFolderCalls.last?.startingAt)
        XCTAssertEqual(harness.folderAccessService.chooseFolderCalls.last?.prompt, "Choose This Folder")
        XCTAssertEqual(harness.setupStore.sourceItems, [other])
    }

    @MainActor
    func testChooseSourceFolderCancelledChangesNothing() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let harness = fixture.harness
        harness.folderAccessService.nextChosenFolder = nil

        let cancelledAtPlace = await fixture.coordinator.chooseSourceFolder(
            openingAt: URL(fileURLWithPath: "/Users/someone/Desktop", isDirectory: true)
        )
        let cancelledAtDefault = await fixture.coordinator.chooseSourceFolder(openingAt: nil)

        XCTAssertFalse(cancelledAtPlace)
        XCTAssertFalse(cancelledAtDefault)
        XCTAssertNil(fixture.errors.last)
        XCTAssertEqual(harness.setupStore.sourcePath, "")
        XCTAssertTrue(harness.setupStore.sourceItems.isEmpty)
        XCTAssertEqual(harness.preferencesStore.lastManualSourcePath, "")
        XCTAssertNil(harness.preferencesStore.bookmark(for: "manual.source"))
    }

    @MainActor
    func testChooseFolderValidationFailureSurfacesErrorWithoutChangingState() async {
        let sourceURL = URL(fileURLWithPath: "/Volumes/Locked")
        let harness = AppStateHarness()
        let resolver = BookmarkPathResolver(
            preferencesStore: harness.preferencesStore,
            folderAccessService: harness.folderAccessService
        )
        harness.folderAccessService.nextChosenFolders = [sourceURL]
        harness.folderAccessService.validationFailures[sourceURL.path] = FolderValidationError.unreadable(
            role: .source,
            path: sourceURL.path
        )
        var transientError: String?
        let coordinator = SetupCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            folderAccessService: harness.folderAccessService,
            profilesRepository: harness.repository,
            droppedItemStager: DroppedItemStager(),
            bookmarkPathResolver: resolver,
            navigate: { _ in },
            setTransientErrorMessage: { transientError = $0 }
        )

        await coordinator.chooseSourceFolder()

        XCTAssertEqual(
            transientError,
            "Chronoframe cannot read the source folder. Choose it again to grant access, or pick a folder you have permission to open. Path: /Volumes/Locked."
        )
        XCTAssertEqual(harness.setupStore.sourcePath, "")
        XCTAssertNil(harness.preferencesStore.bookmark(for: "manual.source"))
    }

    @MainActor
    func testProfileLifecyclePreservesBookmarksAndSelection() {
        let harness = AppStateHarness()
        let resolver = BookmarkPathResolver(
            preferencesStore: harness.preferencesStore,
            folderAccessService: harness.folderAccessService
        )
        var route: AppRoute?
        let coordinator = SetupCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            folderAccessService: harness.folderAccessService,
            profilesRepository: harness.repository,
            droppedItemStager: DroppedItemStager(),
            bookmarkPathResolver: resolver,
            navigate: { route = $0 },
            setTransientErrorMessage: { _ in }
        )

        harness.repository.profiles = [
            Profile(name: "travel", sourcePath: "/Volumes/Card", destinationPath: "/Volumes/Trips")
        ]
        harness.preferencesStore.storeBookmark(FolderBookmark(key: "manual.source", path: "/Volumes/Card", data: Data([0x01])))
        harness.preferencesStore.storeBookmark(FolderBookmark(key: "manual.destination", path: "/Volumes/Trips", data: Data([0x02])))

        coordinator.refreshProfiles()
        coordinator.useProfile(named: "travel")

        XCTAssertEqual(harness.setupStore.selectedProfileName, "travel")
        XCTAssertEqual(harness.historyStore.destinationRoot, "/Volumes/Trips")

        harness.setupStore.newProfileName = "archive"
        coordinator.saveCurrentPathsAsProfile()

        XCTAssertNil(route)
        XCTAssertEqual(harness.repository.savedProfiles.last?.name, "archive")
        XCTAssertEqual(harness.setupStore.selectedProfileName, "archive")
        XCTAssertEqual(harness.preferencesStore.bookmark(for: "profile.archive.source")?.path, "/Volumes/Card")
        XCTAssertEqual(harness.preferencesStore.bookmark(for: "profile.archive.destination")?.path, "/Volumes/Trips")

        coordinator.deleteProfile(named: "travel")
        XCTAssertEqual(harness.repository.deletedProfileNames, ["travel"])
    }

    @MainActor
    func testUseAndClearProfileRestoreBookmarkedPathsAndHistory() {
        let harness = AppStateHarness()
        let resolver = BookmarkPathResolver(
            preferencesStore: harness.preferencesStore,
            folderAccessService: harness.folderAccessService
        )
        let coordinator = SetupCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            folderAccessService: harness.folderAccessService,
            profilesRepository: harness.repository,
            droppedItemStager: DroppedItemStager(),
            bookmarkPathResolver: resolver,
            navigate: { _ in },
            setTransientErrorMessage: { _ in }
        )

        harness.repository.profiles = [
            Profile(name: "travel", sourcePath: "/Volumes/YAML-Card", destinationPath: "/Volumes/YAML-Trips")
        ]
        harness.preferencesStore.lastManualSourcePath = "/Volumes/ManualCard"
        harness.preferencesStore.lastManualDestinationPath = "/Volumes/ManualArchive"
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "profile.travel.source", path: "/Volumes/Bookmark-Card", data: Data([0x03]))
        )
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "profile.travel.destination", path: "/Volumes/Bookmark-Trips", data: Data([0x04]))
        )
        harness.folderAccessService.resolvedBookmarks["profile.travel.source"] = ResolvedFolderBookmark(
            url: URL(fileURLWithPath: "/Volumes/Resolved-Card")
        )
        harness.folderAccessService.resolvedBookmarks["profile.travel.destination"] = ResolvedFolderBookmark(
            url: URL(fileURLWithPath: "/Volumes/Resolved-Trips"),
            refreshedBookmark: FolderBookmark(key: "profile.travel.destination", path: "/Volumes/Resolved-Trips", data: Data([0x44]))
        )

        coordinator.refreshProfiles()
        coordinator.useProfile(named: "travel")

        // CF-25: choosing a profile is user-started, so it may mount the
        // profile's share; only launch and background restores never mount.
        let profileRequests = harness.folderAccessService.mountingRequests.filter { $0.key.hasPrefix("profile.travel.") }
        XCTAssertFalse(profileRequests.isEmpty)
        XCTAssertTrue(profileRequests.allSatisfy { $0.mounting == .allowed })

        XCTAssertEqual(harness.setupStore.sourcePath, "/Volumes/Resolved-Card")
        XCTAssertEqual(harness.setupStore.destinationPath, "/Volumes/Resolved-Trips")
        XCTAssertEqual(harness.historyStore.destinationRoot, "/Volumes/Resolved-Trips")

        coordinator.clearSelectedProfile()

        XCTAssertEqual(harness.setupStore.selectedProfileName, "")
        XCTAssertEqual(harness.historyStore.destinationRoot, "/Volumes/ManualArchive")
        XCTAssertEqual(harness.preferencesStore.lastSelectedProfileName, "")
    }

    @MainActor
    func testSaveCurrentPathsAsProfileValidatesInputs() {
        let harness = AppStateHarness()
        let resolver = BookmarkPathResolver(
            preferencesStore: harness.preferencesStore,
            folderAccessService: harness.folderAccessService
        )
        var transientError: String?
        let coordinator = SetupCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            folderAccessService: harness.folderAccessService,
            profilesRepository: harness.repository,
            droppedItemStager: DroppedItemStager(),
            bookmarkPathResolver: resolver,
            navigate: { _ in },
            setTransientErrorMessage: { transientError = $0 }
        )

        coordinator.saveCurrentPathsAsProfile()
        XCTAssertEqual(transientError, "Enter a profile name before saving.")

        transientError = nil
        harness.setupStore.newProfileName = "travel"
        coordinator.saveCurrentPathsAsProfile()
        XCTAssertEqual(transientError, "Choose both a source and destination before saving a profile.")
    }

    // MARK: - Folder list (CLP WP-04)

    @MainActor
    func testAddOneFolderBehavesLikeSelectSource() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let folder = try fixture.makeFolder("Alpha")
        let setup = fixture.harness.setupStore
        let preferences = fixture.harness.preferencesStore

        await fixture.coordinator.addSourceItems([folder])

        XCTAssertNil(fixture.errors.last)
        XCTAssertEqual(setup.sourcePath, folder.path)
        XCTAssertEqual(setup.sourceURL, folder)
        XCTAssertFalse(setup.usingDroppedSource)
        XCTAssertEqual(setup.sourceItems, [folder])
        XCTAssertEqual(preferences.lastManualSourcePath, folder.path)
        XCTAssertEqual(preferences.bookmark(for: "manual.source")?.path, folder.path)
        XCTAssertEqual(preferences.manualSourceItemPaths, [folder.path])
        XCTAssertTrue(preferences.bookmarkKeys(withPrefix: "manual.sourceItem.").isEmpty)
        XCTAssertFalse(fixture.stagingDirectoryExists, "One folder must not be staged")
    }

    @MainActor
    func testAddSecondFolderStagesBothAndLabelsCount() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")
        let setup = fixture.harness.setupStore
        let preferences = fixture.harness.preferencesStore

        await fixture.coordinator.addSourceItems([first])
        await fixture.coordinator.addSourceItems([second])

        XCTAssertNil(fixture.errors.last)
        XCTAssertTrue(fixture.stager.isStagingPath(setup.sourcePath))
        XCTAssertEqual(setup.droppedSourceLabel, "2 folders")
        XCTAssertEqual(setup.droppedSourceItemCount, 2)
        XCTAssertEqual(setup.sourceItems, [first, second])
        XCTAssertEqual(
            MediaDiscovery.dropManifestLookup(inSourceRoot: setup.sourcePath),
            .items([first.path, second.path])
        )
        XCTAssertEqual(preferences.manualSourceItemPaths, [first.path, second.path])
        XCTAssertEqual(preferences.bookmark(for: "manual.sourceItem.0")?.path, first.path)
        XCTAssertEqual(preferences.bookmark(for: "manual.sourceItem.1")?.path, second.path)
        XCTAssertEqual(
            preferences.lastManualSourcePath,
            first.path,
            "A staging path must never be remembered as the last manual folder"
        )
    }

    @MainActor
    func testRemoveBackToOneFolderDropsStaging() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")
        let setup = fixture.harness.setupStore
        let preferences = fixture.harness.preferencesStore

        await fixture.coordinator.addSourceItems([first, second])
        let stagingDirectory = setup.sourcePath
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagingDirectory))

        await fixture.coordinator.removeSourceItem(second)

        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingDirectory), "The old staging directory must be removed")
        XCTAssertEqual(setup.sourcePath, first.path)
        XCTAssertFalse(setup.usingDroppedSource)
        XCTAssertEqual(setup.sourceItems, [first])
        XCTAssertEqual(preferences.manualSourceItemPaths, [first.path])
        XCTAssertTrue(preferences.bookmarkKeys(withPrefix: "manual.sourceItem.").isEmpty)
        XCTAssertEqual(preferences.lastManualSourcePath, first.path)
    }

    @MainActor
    func testRemoveLastFolderClearsSource() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let folder = try fixture.makeFolder("Alpha")
        let setup = fixture.harness.setupStore
        let preferences = fixture.harness.preferencesStore

        await fixture.coordinator.addSourceItems([folder])
        await fixture.coordinator.removeSourceItem(folder)

        XCTAssertEqual(setup.sourcePath, "")
        XCTAssertNil(setup.sourceURL)
        XCTAssertFalse(setup.usingDroppedSource)
        XCTAssertTrue(setup.sourceItems.isEmpty)
        XCTAssertEqual(preferences.lastManualSourcePath, "")
        XCTAssertNil(preferences.bookmark(for: "manual.source"))
        XCTAssertTrue(preferences.bookmarkKeys(withPrefix: "manual.sourceItem.").isEmpty)
        XCTAssertEqual(preferences.manualSourceItemPaths, [])
    }

    /// chronoframe-planning#85: the one saved folder is on a drive that is not
    /// connected. The row is shown, so its remove button has to work.
    @MainActor
    func testRemovingTheOnlyFolderWorksWhenItCannotBeReached() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let folder = try fixture.makeFolder("Alpha")
        let preferences = fixture.harness.preferencesStore

        await fixture.coordinator.addSourceItems([folder])
        try FileManager.default.removeItem(at: folder)

        let relaunched = fixture.relaunch()
        relaunched.coordinator.bootstrap()
        XCTAssertEqual(
            relaunched.setupStore.unreachableSources.map(\.path), [folder.path], "The unreachable folder is still shown"
        )

        await relaunched.coordinator.removeSourceItem(folder)

        XCTAssertEqual(relaunched.setupStore.sourcePath, "")
        XCTAssertTrue(relaunched.setupStore.sourceItems.isEmpty)
        XCTAssertEqual(preferences.lastManualSourcePath, "")
        XCTAssertNil(preferences.bookmark(for: "manual.source"))
        XCTAssertEqual(preferences.manualSourceItemPaths, [])

        let again = fixture.relaunch()
        again.coordinator.bootstrap()
        XCTAssertEqual(again.setupStore.sourcePath, "", "A removed folder must not come back")
    }

    @MainActor
    func testRemovingAnotherFolderKeepsTheUnreachableOne() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let folder = try fixture.makeFolder("Alpha")
        let other = try fixture.makeFolder("Beta")

        await fixture.coordinator.addSourceItems([folder])
        try FileManager.default.removeItem(at: folder)
        let relaunched = fixture.relaunch()
        relaunched.coordinator.bootstrap()

        await relaunched.coordinator.removeSourceItem(other)

        XCTAssertEqual(relaunched.setupStore.unreachableSources.map(\.path), [folder.path])
        XCTAssertEqual(fixture.harness.preferencesStore.lastManualSourcePath, folder.path)
    }

    @MainActor
    func testAddNestedFolderShowsMessageAndKeepsList() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let parent = try fixture.makeFolder("Alpha")
        let nested = try fixture.makeFolder("Alpha/Inner")
        let setup = fixture.harness.setupStore

        await fixture.coordinator.addSourceItems([parent])
        await fixture.coordinator.addSourceItems([nested])

        XCTAssertEqual(
            fixture.errors.last,
            "\u{201C}Inner\u{201D} is already covered because it is inside \u{201C}Alpha\u{201D}."
        )
        XCTAssertEqual(setup.sourceItems, [parent])
        XCTAssertEqual(setup.sourcePath, parent.path)
    }

    @MainActor
    func testDropAppendsToExistingList() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")
        let setup = fixture.harness.setupStore

        await fixture.coordinator.addSourceItems([first])
        await fixture.coordinator.applyDrop(urls: [second])

        XCTAssertEqual(setup.sourceItems, [first, second], "A drop appends to the list instead of replacing it")
        XCTAssertEqual(setup.droppedSourceLabel, "2 folders")
        XCTAssertTrue(fixture.stager.isStagingPath(setup.sourcePath))
        XCTAssertEqual(fixture.routes, [.organize(.setup)])
    }

    @MainActor
    func testChooseSourceFolderUsesMultiPicker() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")
        let decoy = try fixture.makeFolder("Decoy")
        let setup = fixture.harness.setupStore

        // The single-folder picker would return the decoy; only the
        // multi-picker returns both folders.
        fixture.harness.folderAccessService.nextChosenFolder = decoy
        fixture.harness.folderAccessService.nextChosenFolders = [first, second]

        await fixture.coordinator.chooseSourceFolder()

        XCTAssertEqual(setup.sourceItems, [first, second])
        XCTAssertFalse(setup.sourceItems.contains(decoy))
        XCTAssertEqual(fixture.harness.folderAccessService.chooseFolderCalls.last?.prompt, "Add Folders")
    }

    @MainActor
    func testSelectSourceFolderReplacesTheList() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")
        let third = try fixture.makeFolder("Gamma")
        let setup = fixture.harness.setupStore

        await fixture.coordinator.addSourceItems([first, second])
        let stagingDirectory = setup.sourcePath
        await fixture.coordinator.selectSourceFolder(third)

        XCTAssertEqual(setup.sourceItems, [third])
        XCTAssertEqual(setup.sourcePath, third.path)
        XCTAssertFalse(setup.usingDroppedSource)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingDirectory))
        XCTAssertEqual(fixture.harness.preferencesStore.manualSourceItemPaths, [third.path])
    }

    @MainActor
    func testAddAfterRelaunchKeepsThePlainSingleFolder() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")

        await fixture.coordinator.addSourceItems([first])
        let relaunched = fixture.relaunch()
        relaunched.coordinator.bootstrap()
        XCTAssertEqual(relaunched.setupStore.sourcePath, first.path)

        await relaunched.coordinator.addSourceItems([second])

        XCTAssertEqual(relaunched.setupStore.sourceItems, [first, second])
    }

    @MainActor
    func testSelectDestinationOverlappingListedFolderIsRefused() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let folder = try fixture.makeFolder("Alpha")
        let inside = try fixture.makeFolder("Alpha/Out")
        let safe = try fixture.makeFolder("Safe")
        let setup = fixture.harness.setupStore
        let preferences = fixture.harness.preferencesStore

        await fixture.coordinator.selectDestinationFolder(safe)
        XCTAssertEqual(setup.destinationPath, safe.path)
        await fixture.coordinator.addSourceItems([folder])

        await fixture.coordinator.selectDestinationFolder(inside)

        XCTAssertEqual(
            fixture.errors.last,
            "\u{201C}Alpha\u{201D} and the destination overlap. Choose a destination outside the folders you are organizing; nothing was changed."
        )
        XCTAssertEqual(setup.destinationPath, safe.path, "The destination must stay as it was")
        XCTAssertEqual(preferences.lastManualDestinationPath, safe.path)
    }

    @MainActor
    func testSaveProfileRefusedWithSeveralFolders() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")
        let setup = fixture.harness.setupStore

        await fixture.coordinator.addSourceItems([first, second])
        setup.destinationPath = "/Volumes/Archive"
        setup.newProfileName = "trip"

        fixture.coordinator.saveCurrentPathsAsProfile()

        XCTAssertEqual(
            fixture.errors.last,
            "A saved profile holds one folder. Keep this list as it is (Chronoframe remembers it), or remove the extra folders to save a profile."
        )
        XCTAssertTrue(fixture.harness.repository.savedProfiles.isEmpty)
        XCTAssertEqual(setup.newProfileName, "trip")
    }

    @MainActor
    func testBootstrapRestoresListAndRestages() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")

        await fixture.coordinator.addSourceItems([first, second])
        let previousStaging = fixture.harness.setupStore.sourcePath

        let relaunched = fixture.relaunch()
        relaunched.coordinator.bootstrap()
        let restored = await waitForCondition { relaunched.setupStore.sourceItems.count == 2 }

        XCTAssertTrue(restored, "The saved folder list must come back at launch")
        XCTAssertEqual(relaunched.setupStore.sourceItems, [first, second])
        let stagingDirectory = relaunched.setupStore.sourcePath
        XCTAssertTrue(fixture.stager.isStagingPath(stagingDirectory))
        XCTAssertNotEqual(stagingDirectory, previousStaging, "Launch builds a fresh staging directory")
        XCTAssertFalse(FileManager.default.fileExists(atPath: previousStaging))
        XCTAssertEqual(relaunched.setupStore.droppedSourceLabel, "2 folders")
        XCTAssertEqual(
            MediaDiscovery.dropManifestLookup(inSourceRoot: stagingDirectory),
            .items([first.path, second.path])
        )
    }

    @MainActor
    func testBootstrapSkipsUnresolvableItemButKeepsItSaved() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")
        let third = try fixture.makeFolder("Gamma")

        await fixture.coordinator.addSourceItems([first, second, third])
        fixture.harness.folderAccessService.bookmarkResolutionFailures.insert("manual.sourceItem.1")

        let relaunched = fixture.relaunch()
        relaunched.coordinator.bootstrap()
        let restored = await waitForCondition { relaunched.setupStore.sourceItems.count == 2 }

        XCTAssertTrue(restored)
        XCTAssertEqual(relaunched.setupStore.sourceItems, [first, third], "This session uses what is reachable")
        // A bookmark that merely failed to resolve (an unmounted drive) is not proof the folder is gone.
        XCTAssertEqual(fixture.harness.preferencesStore.manualSourceItemPaths, [first.path, second.path, third.path])
        let keys = fixture.harness.preferencesStore.bookmarkKeys(withPrefix: "manual.sourceItem.").sorted()
        XCTAssertEqual(keys, ["manual.sourceItem.0", "manual.sourceItem.1", "manual.sourceItem.2"])
        XCTAssertEqual(fixture.harness.preferencesStore.bookmark(for: "manual.sourceItem.1")?.path, second.path)
    }

    @MainActor
    func testUnreachableItemComesBackWhenItResolvesAgain() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")
        let third = try fixture.makeFolder("Gamma")

        await fixture.coordinator.addSourceItems([first, second, third])
        fixture.harness.folderAccessService.bookmarkResolutionFailures.insert("manual.sourceItem.1")
        let firstLaunch = fixture.relaunch()
        firstLaunch.coordinator.bootstrap()
        _ = await waitForCondition { firstLaunch.setupStore.sourceItems.count == 2 }

        fixture.harness.folderAccessService.bookmarkResolutionFailures.removeAll()
        let secondLaunch = fixture.relaunch()
        secondLaunch.coordinator.bootstrap()
        let restored = await waitForCondition { secondLaunch.setupStore.sourceItems.count == 3 }

        XCTAssertTrue(restored, "Reconnecting the drive must bring the whole list back")
        XCTAssertEqual(secondLaunch.setupStore.sourceItems, [first, second, third])
    }

    @MainActor
    func testEditingAfterPartialRestoreKeepsTheUnreachableItemSaved() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")
        let third = try fixture.makeFolder("Gamma")
        let fourth = try fixture.makeFolder("Delta")

        await fixture.coordinator.addSourceItems([first, second, third])
        fixture.harness.folderAccessService.bookmarkResolutionFailures.insert("manual.sourceItem.1")
        let relaunched = fixture.relaunch()
        relaunched.coordinator.bootstrap()
        _ = await waitForCondition { relaunched.setupStore.sourceItems.count == 2 }

        await relaunched.coordinator.addSourceItems([fourth])

        let preferences = fixture.harness.preferencesStore
        XCTAssertEqual(relaunched.setupStore.sourceItems, [first, third, fourth])
        XCTAssertEqual(
            preferences.manualSourceItemPaths,
            [first.path, third.path, fourth.path, second.path],
            "An edit rewrites the visible items and keeps the unreachable one"
        )
        XCTAssertEqual(preferences.bookmark(for: "manual.sourceItem.3")?.path, second.path)
    }

    /// A folder from History replaces the list, unreachable entries included,
    /// so the next edit does not write them back.
    @MainActor
    func testReplacingTheListKeepsUnreachableEntriesOutOfTheNextEdit() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")
        let third = try fixture.makeFolder("Gamma")
        let fourth = try fixture.makeFolder("Delta")

        await fixture.coordinator.addSourceItems([first, second, third])
        fixture.harness.folderAccessService.bookmarkResolutionFailures.insert("manual.sourceItem.1")
        let relaunched = fixture.relaunch()
        relaunched.coordinator.bootstrap()
        _ = await waitForCondition { relaunched.setupStore.sourceItems.count == 2 }

        await relaunched.coordinator.replaceSources(withPath: first.path)
        await relaunched.coordinator.addSourceItems([fourth])

        let preferences = fixture.harness.preferencesStore
        XCTAssertEqual(preferences.manualSourceItemPaths, [first.path, fourth.path])
        XCTAssertFalse(preferences.manualSourceItemPaths.contains(second.path))
    }

    @MainActor
    func testBootstrapUsesTheOneReachableFolderAndKeepsTheSavedList() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")

        await fixture.coordinator.addSourceItems([first])
        await fixture.coordinator.addSourceItems([second])
        fixture.harness.folderAccessService.bookmarkResolutionFailures.insert("manual.sourceItem.1")

        let relaunched = fixture.relaunch()
        relaunched.coordinator.bootstrap()
        let restored = await waitForCondition { relaunched.setupStore.sourceItems == [first] }

        XCTAssertTrue(restored)
        XCTAssertEqual(relaunched.setupStore.sourcePath, first.path)
        XCTAssertFalse(relaunched.setupStore.usingDroppedSource)
        XCTAssertEqual(fixture.harness.preferencesStore.manualSourceItemPaths, [first.path, second.path])
        XCTAssertEqual(
            fixture.harness.preferencesStore.bookmarkKeys(withPrefix: "manual.sourceItem.").sorted(),
            ["manual.sourceItem.0", "manual.sourceItem.1"]
        )
    }

    @MainActor
    func testBootstrapWithNoReachableItemDoesNotFallBackToAnOlderFolder() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let old = try fixture.makeFolder("Old")
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")

        await fixture.coordinator.addSourceItems([old])
        await fixture.coordinator.addSourceItems([first, second])
        await fixture.coordinator.removeSourceItem(old)
        fixture.harness.folderAccessService.bookmarkResolutionFailures.insert("manual.sourceItem.0")
        fixture.harness.folderAccessService.bookmarkResolutionFailures.insert("manual.sourceItem.1")

        let relaunched = fixture.relaunch()
        relaunched.coordinator.bootstrap()

        XCTAssertEqual(relaunched.setupStore.sourcePath, "", "A copy must not start from a folder the user last replaced")
        XCTAssertTrue(relaunched.setupStore.sourceItems.isEmpty)
        XCTAssertEqual(fixture.harness.preferencesStore.manualSourceItemPaths, [first.path, second.path])
        XCTAssertEqual(
            fixture.harness.preferencesStore.bookmarkKeys(withPrefix: "manual.sourceItem.").sorted(),
            ["manual.sourceItem.0", "manual.sourceItem.1"]
        )
    }

    @MainActor
    func testSingleLooseFileListIsRestoredAtLaunch() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let old = try fixture.makeFolder("Old")
        let file = fixture.root.appendingPathComponent("loose.jpg")
        try Data("x".utf8).write(to: file)
        fixture.harness.folderAccessService.validationFailures[file.path] =
            FolderValidationError.notDirectory(role: .source, path: file.path)

        await fixture.coordinator.addSourceItems([old])
        await fixture.coordinator.addSourceItems([file])
        await fixture.coordinator.removeSourceItem(old)
        XCTAssertEqual(fixture.harness.setupStore.sourceItems, [file.resolvingSymlinksInPath()], "Setup for the test")

        let relaunched = fixture.relaunch()
        relaunched.coordinator.bootstrap()
        let restored = await waitForCondition { fixture.stager.isStagingPath(relaunched.setupStore.sourcePath) }

        XCTAssertTrue(restored, "The one-file list the user last chose must come back, not the older folder")
        XCTAssertEqual(relaunched.setupStore.sourceItems, [file.resolvingSymlinksInPath()])
        XCTAssertTrue(relaunched.setupStore.usingDroppedSource)
        XCTAssertEqual(
            MediaDiscovery.dropManifestLookup(inSourceRoot: relaunched.setupStore.sourcePath),
            .items([file.resolvingSymlinksInPath().path])
        )
    }

    @MainActor
    func testBootstrapWithProfileKeepsProfileSource() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")

        await fixture.coordinator.addSourceItems([first, second])
        fixture.harness.repository.profiles = [
            Profile(name: "travel", sourcePath: "/Volumes/YAML-Card", destinationPath: "/Volumes/YAML-Trips")
        ]
        fixture.harness.preferencesStore.lastSelectedProfileName = "travel"

        let relaunched = fixture.relaunch()
        relaunched.setupStore.selectedProfileName = "travel"
        relaunched.coordinator.bootstrap()

        let restagedEarly = await waitForCondition(timeoutNanoseconds: 300_000_000) {
            relaunched.setupStore.sourceItems.count == 2
        }
        XCTAssertFalse(restagedEarly, "A selected profile hides the folder list; launch must not restage it")
        XCTAssertTrue(relaunched.setupStore.usingProfile)
        XCTAssertEqual(relaunched.setupStore.sourcePath, "/Volumes/YAML-Card")
        XCTAssertFalse(relaunched.setupStore.usingDroppedSource)

        relaunched.coordinator.clearSelectedProfile()
        let restored = await waitForCondition { fixture.stager.isStagingPath(relaunched.setupStore.sourcePath) }

        XCTAssertTrue(restored, "Clearing the profile brings the folder list back")
        XCTAssertEqual(relaunched.setupStore.sourceItems, [first, second])
        XCTAssertEqual(relaunched.setupStore.droppedSourceLabel, "2 folders")
    }

    @MainActor
    func testDropLooseFileIsStaged() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let file = fixture.root.appendingPathComponent("loose.jpg")
        try Data("x".utf8).write(to: file)
        // The real service rejects a file as a "folder to organize"; a dropped file is staged instead.
        fixture.harness.folderAccessService.validationFailures[file.path] =
            FolderValidationError.notDirectory(role: .source, path: file.path)
        let setup = fixture.harness.setupStore

        await fixture.coordinator.applyDrop(urls: [file])

        XCTAssertNil(fixture.errors.last)
        XCTAssertEqual(setup.sourceItems, [file.resolvingSymlinksInPath()])
        XCTAssertTrue(setup.usingDroppedSource)
        XCTAssertTrue(fixture.stager.isStagingPath(setup.sourcePath))
        XCTAssertEqual(
            MediaDiscovery.dropManifestLookup(inSourceRoot: setup.sourcePath),
            .items([file.resolvingSymlinksInPath().path])
        )
    }

    @MainActor
    func testDropFileAndFolderTogetherStagesBoth() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let folder = try fixture.makeFolder("Alpha")
        let file = fixture.root.appendingPathComponent("loose.jpg")
        try Data("x".utf8).write(to: file)
        let resolvedFile = file.resolvingSymlinksInPath()
        fixture.harness.folderAccessService.validationFailures[file.path] =
            FolderValidationError.notDirectory(role: .source, path: file.path)
        let setup = fixture.harness.setupStore

        await fixture.coordinator.applyDrop(urls: [folder, file])

        XCTAssertNil(fixture.errors.last)
        XCTAssertEqual(setup.sourceItems, [folder, resolvedFile])
        XCTAssertTrue(setup.usingDroppedSource)
        XCTAssertEqual(
            MediaDiscovery.dropManifestLookup(inSourceRoot: setup.sourcePath),
            .items([folder.path, resolvedFile.path])
        )
    }

    @MainActor
    func testRestoreWithFewerResolvedItemsListsOnlyWhatARunWillUse() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")
        let third = try fixture.makeFolder("Gamma")
        let setup = fixture.harness.setupStore

        fixture.harness.repository.profiles = [
            Profile(name: "travel", sourcePath: "/Volumes/YAML-Card", destinationPath: "/Volumes/YAML-Trips")
        ]
        await fixture.coordinator.addSourceItems([first])
        await fixture.coordinator.addSourceItems([second, third])
        fixture.coordinator.refreshProfiles()
        fixture.coordinator.useProfile(named: "travel")
        XCTAssertEqual(setup.sourceItems, [first, second, third], "Setup for the test: the list is hidden, not deleted")

        fixture.harness.folderAccessService.bookmarkResolutionFailures.insert("manual.sourceItem.1")
        fixture.harness.folderAccessService.bookmarkResolutionFailures.insert("manual.sourceItem.2")
        fixture.coordinator.clearSelectedProfile()
        let restored = await waitForCondition { setup.sourceItems == [first] && setup.sourcePath == first.path }

        XCTAssertTrue(restored)
        XCTAssertFalse(fixture.stager.isStagingPath(setup.sourcePath))
        XCTAssertFalse(setup.usingDroppedSource)
        XCTAssertEqual(
            fixture.harness.preferencesStore.manualSourceItemPaths,
            [first.path, second.path, third.path],
            "Unreachable folders stay in the saved list"
        )
    }

    @MainActor
    func testClearProfileRestoresList() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")
        let setup = fixture.harness.setupStore

        fixture.harness.repository.profiles = [
            Profile(name: "travel", sourcePath: "/Volumes/YAML-Card", destinationPath: "/Volumes/YAML-Trips")
        ]
        await fixture.coordinator.addSourceItems([first, second])
        let previousStaging = setup.sourcePath
        fixture.coordinator.refreshProfiles()

        fixture.coordinator.useProfile(named: "travel")
        XCTAssertEqual(setup.sourcePath, "/Volumes/YAML-Card")
        XCTAssertEqual(setup.sourceItems, [first, second], "Selecting a profile hides the list without deleting it")

        fixture.coordinator.clearSelectedProfile()
        let restored = await waitForCondition { fixture.stager.isStagingPath(setup.sourcePath) }

        XCTAssertTrue(restored, "Clearing the profile must bring the folder list back")
        XCTAssertEqual(setup.sourceItems, [first, second])
        XCTAssertEqual(setup.droppedSourceLabel, "2 folders")
        XCTAssertNotEqual(setup.sourcePath, previousStaging)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: previousStaging),
            "The staging directory left behind by the profile switch must be removed"
        )
        XCTAssertEqual(
            MediaDiscovery.dropManifestLookup(inSourceRoot: setup.sourcePath),
            .items([first.path, second.path])
        )
    }

    @MainActor
    func testAddKeepsProcessingAfterARejectedFolder() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let parent = try fixture.makeFolder("Alpha")
        let nested = try fixture.makeFolder("Alpha/Inner")
        let other = try fixture.makeFolder("Beta")
        let setup = fixture.harness.setupStore

        await fixture.coordinator.addSourceItems([parent, nested, other])

        XCTAssertEqual(setup.sourceItems, [parent, other], "A rejected folder must not drop the ones after it")
        XCTAssertEqual(
            fixture.errors.last,
            "\u{201C}Inner\u{201D} is already covered because it is inside \u{201C}Alpha\u{201D}."
        )
    }

    @MainActor
    func testAddReportsEveryRejection() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let parent = try fixture.makeFolder("Alpha")
        let nestedOne = try fixture.makeFolder("Alpha/One")
        let nestedTwo = try fixture.makeFolder("Alpha/Two")

        await fixture.coordinator.addSourceItems([parent, nestedOne, nestedTwo])

        let message = try XCTUnwrap(fixture.errors.last)
        XCTAssertTrue(message.contains("\u{201C}One\u{201D}"))
        XCTAssertTrue(message.contains("\u{201C}Two\u{201D}"))
    }

    @MainActor
    func testDropOfOnlyRejectedItemsStaysOnTheCurrentScreen() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let parent = try fixture.makeFolder("Alpha")
        let nested = try fixture.makeFolder("Alpha/Inner")

        await fixture.coordinator.addSourceItems([parent])
        await fixture.coordinator.applyDrop(urls: [nested])

        XCTAssertNotNil(fixture.errors.last)
        XCTAssertEqual(fixture.routes, [], "A drop that changed nothing must not navigate")
        XCTAssertEqual(fixture.harness.setupStore.sourceItems, [parent])
    }

    @MainActor
    func testAddWhileProfileActiveLeavesProfileAndSeedsFromItsFolder() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let remembered = try fixture.makeFolder("Remembered")
        let profileFolder = try fixture.makeFolder("ProfileCard")
        let added = try fixture.makeFolder("Added")
        let setup = fixture.harness.setupStore
        let preferences = fixture.harness.preferencesStore

        await fixture.coordinator.addSourceItems([remembered])
        fixture.harness.repository.profiles = [
            Profile(name: "travel", sourcePath: profileFolder.path, destinationPath: "/Volumes/YAML-Trips")
        ]
        fixture.coordinator.refreshProfiles()
        fixture.coordinator.useProfile(named: "travel")
        XCTAssertTrue(setup.usingProfile, "Setup for the test")

        await fixture.coordinator.addSourceItems([added])

        XCTAssertFalse(setup.usingProfile, "Adding a folder leaves profile mode")
        XCTAssertEqual(preferences.lastSelectedProfileName, "")
        XCTAssertEqual(
            setup.sourceItems,
            [profileFolder, added],
            "The list starts from the profile's folder, not the last manual folder"
        )
        XCTAssertTrue(fixture.stager.isStagingPath(setup.sourcePath))
    }

    @MainActor
    func testRemoveWhileProfileActiveLeavesProfile() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let profileFolder = try fixture.makeFolder("ProfileCard")
        let setup = fixture.harness.setupStore

        fixture.harness.repository.profiles = [
            Profile(name: "travel", sourcePath: profileFolder.path, destinationPath: "/Volumes/YAML-Trips")
        ]
        fixture.coordinator.refreshProfiles()
        fixture.coordinator.useProfile(named: "travel")

        await fixture.coordinator.removeSourceItem(profileFolder)

        XCTAssertFalse(setup.usingProfile)
        XCTAssertEqual(setup.sourcePath, "")
        XCTAssertTrue(setup.sourceItems.isEmpty)
    }

    // AGENTS-INVARIANT: 1
    @MainActor
    func testStagingNeverLivesInsideAListedFolder() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let first = try fixture.makeFolder("Alpha")
        let second = try fixture.makeFolder("Beta")
        try Data("a".utf8).write(to: first.appendingPathComponent("a.jpg"))
        try Data("b".utf8).write(to: second.appendingPathComponent("b.jpg"))
        let before = [fixture.listing(of: first), fixture.listing(of: second)]

        await fixture.coordinator.addSourceItems([first])
        await fixture.coordinator.addSourceItems([second])

        let staging = fixture.harness.setupStore.sourcePath
        XCTAssertTrue(fixture.stager.isStagingPath(staging))
        for folder in [first, second] {
            XCTAssertFalse(
                URL(fileURLWithPath: staging).path.hasPrefix(folder.path + "/"),
                "The staging directory must not be inside a listed folder"
            )
        }
        XCTAssertEqual([fixture.listing(of: first), fixture.listing(of: second)], before, "Staging must create nothing under a listed folder")
    }

    /// Two removes started before the first one's bookmark write finishes must
    /// both apply: the second must not read the list from before the first.
    @MainActor
    func testOverlappingRemovesBothApply() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let a = try fixture.makeFolder("A")
        let b = try fixture.makeFolder("B")
        let c = try fixture.makeFolder("C")
        let setup = fixture.harness.setupStore
        let coordinator = fixture.coordinator!

        await coordinator.addSourceItems([a, b, c])
        XCTAssertEqual(setup.sourceItems, [a, b, c], "Setup for the test")

        let first = Task { await coordinator.removeSourceItem(a) }
        let second = Task { await coordinator.removeSourceItem(b) }
        await first.value
        await second.value

        XCTAssertEqual(setup.sourceItems, [c], "A removed folder must not come back")
        XCTAssertEqual(setup.sourcePath, c.path)
        XCTAssertEqual(fixture.harness.preferencesStore.manualSourceItemPaths, [c.path])
    }

    /// Adding a folder while a profile is active leaves profile mode; the
    /// destination Setup still shows must stay the one a run can open, and the
    /// one a relaunch restores.
    @MainActor
    func testAddWhileProfileActiveKeepsTheProfileDestination() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let profileFolder = try fixture.makeFolder("ProfileCard")
        let added = try fixture.makeFolder("Added")
        let setup = fixture.harness.setupStore
        let preferences = fixture.harness.preferencesStore

        preferences.lastManualDestinationPath = "/Volumes/ManualArchive"
        preferences.storeBookmark(
            FolderBookmark(key: "manual.destination", path: "/Volumes/ManualArchive", data: Data([0x01]))
        )
        preferences.storeBookmark(
            FolderBookmark(key: "profile.travel.destination", path: "/Volumes/YAML-Trips", data: Data([0x04]))
        )
        fixture.harness.repository.profiles = [
            Profile(name: "travel", sourcePath: profileFolder.path, destinationPath: "/Volumes/YAML-Trips")
        ]
        fixture.coordinator.refreshProfiles()
        fixture.coordinator.useProfile(named: "travel")
        XCTAssertEqual(setup.destinationPath, "/Volumes/YAML-Trips", "Setup for the test")

        await fixture.coordinator.addSourceItems([added])

        XCTAssertFalse(setup.usingProfile)
        XCTAssertEqual(setup.destinationPath, "/Volumes/YAML-Trips", "The destination shown does not change")
        XCTAssertEqual(preferences.lastManualDestinationPath, "/Volumes/YAML-Trips")
        let manual = preferences.bookmark(for: "manual.destination")
        XCTAssertEqual(manual?.path, "/Volumes/YAML-Trips", "A run outside the profile must reach the destination it shows")
        XCTAssertEqual(manual?.data, Data([0x04]))
        XCTAssertEqual(preferences.bookmark(for: "profile.travel.destination")?.data, Data([0x04]), "The profile keeps its own bookmark")

        let relaunched = fixture.relaunch()
        relaunched.coordinator.bootstrap()
        XCTAssertEqual(relaunched.setupStore.destinationPath, "/Volumes/YAML-Trips", "Relaunch restores the same destination")
    }

    /// While a profile is active Setup shows the profile's folder; the hidden
    /// manual list must not reject a destination, and the profile's own
    /// folder must.
    @MainActor
    func testSelectDestinationWhileProfileActiveChecksTheProfileSourceNotTheHiddenList() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let hidden = try fixture.makeFolder("Hidden")
        let insideHidden = try fixture.makeFolder("Hidden/Out")
        let profileSource = try fixture.makeFolder("ProfileSource")
        let insideProfile = try fixture.makeFolder("ProfileSource/Out")
        let safe = try fixture.makeFolder("Safe")
        let setup = fixture.harness.setupStore

        await fixture.coordinator.addSourceItems([hidden])
        fixture.harness.repository.profiles = [
            Profile(name: "travel", sourcePath: profileSource.path, destinationPath: safe.path)
        ]
        fixture.coordinator.refreshProfiles()
        fixture.coordinator.useProfile(named: "travel")
        XCTAssertTrue(setup.usingProfile, "Setup for the test")
        fixture.errors.all.removeAll()

        await fixture.coordinator.selectDestinationFolder(insideHidden)
        XCTAssertNil(fixture.errors.last ?? nil, "A folder Setup does not show must not reject the destination")
        XCTAssertEqual(setup.destinationPath, insideHidden.path)

        await fixture.coordinator.selectDestinationFolder(insideProfile)
        XCTAssertEqual(
            fixture.errors.last,
            "\u{201C}ProfileSource\u{201D} and the destination overlap. Choose a destination outside the folders you are organizing; nothing was changed."
        )
        XCTAssertEqual(setup.destinationPath, insideHidden.path, "A refused destination leaves the previous one")
    }

    /// Use Again from History while a profile is active leaves profile mode;
    /// like add and remove, it must keep the destination Setup shows.
    @MainActor
    func testUseHistoricalSourceWhileProfileActiveKeepsTheProfileDestination() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let profileFolder = try fixture.makeFolder("ProfileCard")
        let card = try fixture.makeFolder("Card")
        let setup = fixture.harness.setupStore
        let preferences = fixture.harness.preferencesStore
        let history = HistoryCoordinator(
            preferencesStore: preferences,
            setupStore: setup,
            historyStore: fixture.harness.historyStore,
            runSessionStore: fixture.harness.runSessionStore,
            deduplicateSessionStore: fixture.harness.deduplicateSessionStore,
            finderService: fixture.harness.finderService,
            navigate: { _ in },
            replaceSources: { [coordinator = fixture.coordinator!] path in
                await coordinator.replaceSources(withPath: path)
            }
        )

        preferences.lastManualDestinationPath = "/Volumes/ManualArchive"
        preferences.storeBookmark(
            FolderBookmark(key: "manual.destination", path: "/Volumes/ManualArchive", data: Data([0x01]))
        )
        preferences.storeBookmark(
            FolderBookmark(key: "profile.travel.destination", path: "/Volumes/YAML-Trips", data: Data([0x04]))
        )
        fixture.harness.repository.profiles = [
            Profile(name: "travel", sourcePath: profileFolder.path, destinationPath: "/Volumes/YAML-Trips")
        ]
        fixture.coordinator.refreshProfiles()
        fixture.coordinator.useProfile(named: "travel")
        XCTAssertEqual(setup.destinationPath, "/Volumes/YAML-Trips", "Setup for the test")

        await history.useHistoricalSource(TransferredSourceRecord(
            sourcePath: card.path,
            firstTransferredAt: Date(),
            lastTransferredAt: Date(),
            runCount: 1,
            lastCopiedCount: 10,
            totalCopiedCount: 10
        ))

        XCTAssertFalse(setup.usingProfile)
        XCTAssertEqual(setup.sourcePath, card.path)
        XCTAssertEqual(setup.destinationPath, "/Volumes/YAML-Trips", "The destination shown does not change")
        XCTAssertEqual(preferences.lastManualDestinationPath, "/Volumes/YAML-Trips")
        let manual = preferences.bookmark(for: "manual.destination")
        XCTAssertEqual(manual?.path, "/Volumes/YAML-Trips", "A run outside the profile must reach the destination it shows")
        XCTAssertEqual(manual?.data, Data([0x04]))
    }

    /// A destination chosen while the profile was active is already the
    /// manual one; leaving the profile must not replace it with the
    /// profile's older bookmark.
    @MainActor
    func testAddAfterChoosingADestinationInAProfileKeepsTheChosenDestination() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let profileFolder = try fixture.makeFolder("ProfileCard")
        let chosen = try fixture.makeFolder("ChosenArchive")
        let added = try fixture.makeFolder("Added")
        let setup = fixture.harness.setupStore
        let preferences = fixture.harness.preferencesStore

        preferences.storeBookmark(
            FolderBookmark(key: "profile.travel.destination", path: "/Volumes/YAML-Trips", data: Data([0x04]))
        )
        fixture.harness.repository.profiles = [
            Profile(name: "travel", sourcePath: profileFolder.path, destinationPath: "/Volumes/YAML-Trips")
        ]
        fixture.coordinator.refreshProfiles()
        fixture.coordinator.useProfile(named: "travel")
        await fixture.coordinator.selectDestinationFolder(chosen)
        XCTAssertFalse(setup.usingProfile, "CF-27: choosing a manual destination leaves profile mode")
        XCTAssertEqual(setup.destinationPath, chosen.path, "Setup for the test")
        let chosenBookmark = preferences.bookmark(for: "manual.destination")
        XCTAssertEqual(chosenBookmark?.path, chosen.path, "Setup for the test")

        await fixture.coordinator.addSourceItems([added])

        XCTAssertFalse(setup.usingProfile)
        XCTAssertEqual(setup.destinationPath, chosen.path)
        XCTAssertEqual(preferences.lastManualDestinationPath, chosen.path)
        XCTAssertEqual(preferences.bookmark(for: "manual.destination"), chosenBookmark, "The newer choice is kept")

        let relaunched = fixture.relaunch()
        relaunched.coordinator.bootstrap()
        XCTAssertEqual(relaunched.setupStore.destinationPath, chosen.path)
    }

    // CF-25: Profile-mode launch must resolve profile bookmarks and retain session scope.
    @MainActor
    func testBootstrapInProfileModeRestoresProfileBookmarksAndAcquiresScope() throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }

        let oldSource = try fixture.makeFolder("old-src")
        let oldDest = try fixture.makeFolder("old-dest")
        let movedSource = try fixture.makeFolder("moved-src")
        let movedDest = try fixture.makeFolder("moved-dest")

        fixture.harness.repository.profiles = [
            Profile(name: "travel", sourcePath: oldSource.path, destinationPath: oldDest.path)
        ]
        fixture.harness.preferencesStore.lastSelectedProfileName = "travel"
        fixture.harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "profile.travel.source", path: oldSource.path, data: Data([0x01]))
        )
        fixture.harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "profile.travel.destination", path: oldDest.path, data: Data([0x02]))
        )
        fixture.harness.folderAccessService.resolvedBookmarks["profile.travel.source"] = ResolvedFolderBookmark(
            url: movedSource,
            refreshedBookmark: FolderBookmark(key: "profile.travel.source", path: movedSource.path, data: Data([0x11]))
        )
        fixture.harness.folderAccessService.resolvedBookmarks["profile.travel.destination"] = ResolvedFolderBookmark(
            url: movedDest,
            refreshedBookmark: FolderBookmark(key: "profile.travel.destination", path: movedDest.path, data: Data([0x22]))
        )

        let relaunchedStore = SetupStore(selectedProfileName: "travel")
        let relaunchedCoordinator = fixture.makeCoordinator(setupStore: relaunchedStore)
        fixture.harness.folderAccessService.scopedAccessRequests = []

        relaunchedCoordinator.bootstrap(restoreBookmarks: true)

        XCTAssertTrue(relaunchedStore.usingProfile)
        XCTAssertEqual(relaunchedStore.sourcePath, movedSource.path)
        XCTAssertEqual(relaunchedStore.destinationPath, movedDest.path)
        XCTAssertTrue(
            fixture.harness.folderAccessService.scopedAccessRequests.contains(["profile.travel.source", "profile.travel.destination"]),
            "Profile-mode launch must acquire session scope for profile bookmarks"
        )
    }

    // CF-27: Choosing a new destination while a profile is active must leave
    // profile mode (adopting the profile's source) so runs use the chosen folder.
    @MainActor
    func testSelectingDestinationWhileProfileActiveClearsProfileAndAdoptsProfileSource() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let profileSource = try fixture.makeFolder("ProfileSource")
        let profileDest = try fixture.makeFolder("ProfileDest")
        let chosenDest = try fixture.makeFolder("ChosenDest")
        let setup = fixture.harness.setupStore
        let preferences = fixture.harness.preferencesStore

        preferences.storeBookmark(
            FolderBookmark(key: "profile.travel.source", path: profileSource.path, data: Data([0x03]))
        )
        fixture.harness.repository.profiles = [
            Profile(name: "travel", sourcePath: profileSource.path, destinationPath: profileDest.path)
        ]
        fixture.coordinator.refreshProfiles()
        fixture.coordinator.useProfile(named: "travel")
        XCTAssertTrue(setup.usingProfile)

        await fixture.coordinator.selectDestinationFolder(chosenDest)

        XCTAssertFalse(setup.usingProfile, "Picking a manual destination must clear selectedProfileName")
        XCTAssertEqual(setup.selectedProfileName, "")
        XCTAssertEqual(preferences.lastSelectedProfileName, "")
        XCTAssertEqual(setup.destinationPath, chosenDest.path)
        XCTAssertEqual(setup.sourcePath, profileSource.path)
        XCTAssertEqual(preferences.lastManualSourcePath, profileSource.path)
        XCTAssertEqual(preferences.bookmark(for: "manual.source")?.path, profileSource.path)
        XCTAssertNil(setup.makeConfiguration(preferences: preferences, mode: .preview).profileName)
    }

    // CF-27: Choosing a new source while a profile is active must leave
    // profile mode (adopting the profile's destination) so runs use the chosen folder.
    @MainActor
    func testSelectingSourceWhileProfileActiveClearsProfileAndAdoptsProfileDestination() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let profileSource = try fixture.makeFolder("ProfileSource")
        let profileDest = try fixture.makeFolder("ProfileDest")
        let chosenSource = try fixture.makeFolder("ChosenSource")
        let setup = fixture.harness.setupStore
        let preferences = fixture.harness.preferencesStore

        preferences.storeBookmark(
            FolderBookmark(key: "profile.travel.destination", path: profileDest.path, data: Data([0x04]))
        )
        fixture.harness.repository.profiles = [
            Profile(name: "travel", sourcePath: profileSource.path, destinationPath: profileDest.path)
        ]
        fixture.coordinator.refreshProfiles()
        fixture.coordinator.useProfile(named: "travel")
        XCTAssertTrue(setup.usingProfile)

        await fixture.coordinator.selectSourceFolder(chosenSource)

        XCTAssertFalse(setup.usingProfile, "Picking a manual source must clear selectedProfileName")
        XCTAssertEqual(setup.selectedProfileName, "")
        XCTAssertEqual(preferences.lastSelectedProfileName, "")
        XCTAssertEqual(setup.sourcePath, chosenSource.path)
        XCTAssertEqual(setup.destinationPath, profileDest.path)
        XCTAssertEqual(preferences.lastManualDestinationPath, profileDest.path)
        XCTAssertEqual(preferences.bookmark(for: "manual.destination")?.path, profileDest.path)
        XCTAssertNil(setup.makeConfiguration(preferences: preferences, mode: .preview).profileName)
    }

    // CF-25 negative: bootstrap(restoreBookmarks: false) in profile mode skips
    // bookmark resolution and scope acquisition.
    @MainActor
    func testBootstrapWithRestoreBookmarksFalseSkipsProfileBookmarkResolution() throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }

        let oldSource = try fixture.makeFolder("old-src")
        let oldDest = try fixture.makeFolder("old-dest")
        let movedSource = try fixture.makeFolder("moved-src")
        fixture.harness.repository.profiles = [
            Profile(name: "travel", sourcePath: oldSource.path, destinationPath: oldDest.path)
        ]
        fixture.harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "profile.travel.source", path: oldSource.path, data: Data([0x01]))
        )
        fixture.harness.folderAccessService.resolvedBookmarks["profile.travel.source"] = ResolvedFolderBookmark(
            url: movedSource
        )

        let store = SetupStore(selectedProfileName: "travel")
        let coordinator = fixture.makeCoordinator(setupStore: store)
        fixture.harness.folderAccessService.scopedAccessRequests = []

        coordinator.bootstrap(restoreBookmarks: false)

        XCTAssertEqual(store.sourcePath, oldSource.path)
        XCTAssertTrue(fixture.harness.folderAccessService.scopedAccessRequests.isEmpty)
    }

    // CF-27 negative: a rejected source or destination pick (validation failure or
    // overlap) while a profile is active must NOT exit profile mode.
    @MainActor
    func testRejectedFolderPickWhileProfileActiveKeepsProfileModeIntact() async throws {
        let fixture = try SetupCoordinatorFixture()
        defer { fixture.tearDown() }
        let profileSource = try fixture.makeFolder("ProfileSource")
        let profileDest = try fixture.makeFolder("ProfileDest")
        let badFolder = try fixture.makeFolder("Unwritable")
        let setup = fixture.harness.setupStore

        fixture.harness.repository.profiles = [
            Profile(name: "travel", sourcePath: profileSource.path, destinationPath: profileDest.path)
        ]
        fixture.coordinator.refreshProfiles()
        fixture.coordinator.useProfile(named: "travel")

        // 1. Unwritable destination rejected → profile stays active.
        fixture.harness.folderAccessService.validationFailures[badFolder.path] =
            FolderValidationError.unwritable(role: .destination, path: badFolder.path)
        await fixture.coordinator.selectDestinationFolder(badFolder)
        XCTAssertTrue(setup.usingProfile)
        XCTAssertEqual(setup.selectedProfileName, "travel")
        XCTAssertEqual(setup.destinationPath, profileDest.path)

        // 2. Destination overlapping profile source rejected → profile stays active.
        await fixture.coordinator.selectDestinationFolder(profileSource)
        XCTAssertTrue(setup.usingProfile)
        XCTAssertEqual(setup.selectedProfileName, "travel")

        // 3. Unreadable source rejected → profile stays active.
        fixture.harness.folderAccessService.validationFailures[badFolder.path] =
            FolderValidationError.unreadable(role: .source, path: badFolder.path)
        await fixture.coordinator.selectSourceFolder(badFolder)
        XCTAssertTrue(setup.usingProfile)
        XCTAssertEqual(setup.selectedProfileName, "travel")
        XCTAssertEqual(setup.sourcePath, profileSource.path)
    }
}

@MainActor
private final class SetupCoordinatorFixture {
    final class Errors {
        var all: [String?] = []
        var last: String? { all.last ?? nil }
    }

    struct Relaunched {
        let setupStore: SetupStore
        let coordinator: SetupCoordinator
    }

    let root: URL
    let stagingRoot: URL
    let harness = AppStateHarness()
    let stager: DroppedItemStager
    let errors = Errors()
    private let routeBox = RouteBox()
    private(set) var coordinator: SetupCoordinator!

    final class RouteBox { var routes: [AppRoute] = [] }

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("setup-coordinator-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = base.resolvingSymlinksInPath()
        stagingRoot = root.appendingPathComponent("drops", isDirectory: true)
        stager = DroppedItemStager(stagingRoot: stagingRoot)
        coordinator = makeCoordinator(setupStore: harness.setupStore)
    }

    var stagingDirectoryExists: Bool {
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: stagingRoot.path)) ?? []
        return !contents.isEmpty
    }

    var routes: [AppRoute] { routeBox.routes }

    func makeCoordinator(setupStore: SetupStore) -> SetupCoordinator {
        let resolver = BookmarkPathResolver(
            preferencesStore: harness.preferencesStore,
            folderAccessService: harness.folderAccessService
        )
        let errors = self.errors
        let routeBox = self.routeBox
        return SetupCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: setupStore,
            historyStore: harness.historyStore,
            folderAccessService: harness.folderAccessService,
            profilesRepository: harness.repository,
            droppedItemStager: stager,
            bookmarkPathResolver: resolver,
            navigate: { routeBox.routes.append($0) },
            setTransientErrorMessage: { errors.all.append($0) }
        )
    }

    /// A second coordinator over the same stored preferences and a blank
    /// `SetupStore`, as after quitting and reopening the app.
    func relaunch() -> Relaunched {
        let store = SetupStore()
        return Relaunched(setupStore: store, coordinator: makeCoordinator(setupStore: store))
    }

    func makeFolder(_ relativePath: String) throws -> URL {
        let url = root.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    func listing(of folder: URL) -> [String] {
        let enumerator = FileManager.default.enumerator(atPath: folder.path)
        return (enumerator?.allObjects as? [String] ?? []).sorted()
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }
}
