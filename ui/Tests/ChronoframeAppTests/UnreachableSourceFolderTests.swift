import Foundation
import XCTest
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
@testable import ChronoframeApp

/// chronoframe-planning#127: a saved source folder that can't be reached is
/// listed, and nothing is previewed or copied while it is.
@MainActor
final class UnreachableSourceFolderTests: XCTestCase {
    private var harness: AppStateHarness!
    private var root: URL!

    override func setUp() async throws {
        harness = AppStateHarness()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("unreachable-source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = base.resolvingSymlinksInPath()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        harness = nil
    }

    func testASavedFolderThatCannotBeReachedIsListedAndBlocksPreviewAndCopy() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: true)

        let model = setupModel()
        XCTAssertFalse(appState.canStartRun)
        XCTAssertFalse(model.canStartRun)
        XCTAssertNotEqual(model.heroBadgeTitle, "Ready to preview")
        XCTAssertTrue(model.readinessMessage.contains("“Gamma”"), model.readinessMessage)
        XCTAssertFalse(model.sourcePathHelper.contains("2 folders"), model.sourcePathHelper)

        await appState.startPreview()
        await appState.startTransfer()

        XCTAssertTrue(harness.engine.preflightConfigurations.isEmpty, "Nothing may be planned or copied")
    }

    func testListShowsTheReachableFoldersAndTheUnreachableOne() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: true)

        let model = setupModel()
        XCTAssertEqual(model.context.sourceItems.map(\.name), ["Alpha", "Beta"])
        XCTAssertEqual(model.context.unreachableSources.map(\.name), ["Gamma"])
        XCTAssertEqual(UnreachableSourceText.rowStatus(model.context.unreachableSources[0]), "Can't be reached")
        XCTAssertEqual(model.sourcePathHelper, "")
        XCTAssertEqual(model.heroBadgeTitle, "Folder can't be reached")
        XCTAssertEqual(model.nextStepSummary, "Reconnect or remove “Gamma”")
        XCTAssertEqual(
            model.readinessMessage,
            "“Gamma” can't be reached. Reconnect it or remove it from the list to see a preview."
        )
        XCTAssertEqual(appState.unreachableSourceMessage, model.readinessMessage)
    }

    func testRemovingTheUnreachableFolderUnblocksAndStaysRemoved() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: true)

        await appState.removeUnreachableSource(harness.setupStore.unreachableSources[0])

        XCTAssertTrue(harness.setupStore.unreachableSources.isEmpty)
        XCTAssertTrue(appState.canStartRun)
        let model = setupModel()
        XCTAssertTrue(model.canStartRun)
        XCTAssertEqual(model.heroBadgeTitle, "Ready to preview")
        XCTAssertEqual(
            model.sourcePathHelper,
            "Chronoframe reads these 2 folders together and never changes what is in them."
        )
        XCTAssertEqual(harness.preferencesStore.manualSourceItemPaths.map(Self.name), ["Alpha", "Beta"])
        XCTAssertNil(harness.preferencesStore.bookmark(for: "manual.sourceItem.2"))

        await appState.startPreview()
        XCTAssertFalse(harness.engine.preflightConfigurations.isEmpty, "A preview may run again")
    }

    func testRemovingTheLastReachableFolderKeepsTheUnreachableOneListed() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: true)
        // Gamma stays away as its saved entry moves up the list.
        harness.folderAccessService.bookmarkResolutionFailures.formUnion(["manual.sourceItem.0", "manual.sourceItem.1"])

        for url in harness.setupStore.sourceItems {
            await appState.removeSourceItem(url)
        }

        XCTAssertTrue(harness.setupStore.sourceItems.isEmpty)
        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Gamma"])
        XCTAssertEqual(harness.preferencesStore.manualSourceItemPaths.map(Self.name), ["Gamma"])
    }

    func testAFolderInTheTrashIsListedAndReportedAsSuch() async throws {
        harness.folderAccessService.resolvedBookmarks["manual.sourceItem.2"] = ResolvedFolderBookmark(
            url: URL(fileURLWithPath: "/Users/someone/.Trash/Gamma"),
            refreshedBookmark: nil
        )

        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: false, expectedReachable: 2)

        let folder = try XCTUnwrap(harness.setupStore.unreachableSources.first)
        XCTAssertTrue(folder.isInTrash)
        XCTAssertEqual(UnreachableSourceText.rowStatus(folder), "Can't be reached. It is in the Trash.")
        // A listed folder only needs putting back, so it isn't told to be chosen again.
        XCTAssertEqual(
            appState.transientErrorMessage,
            "“Gamma” is in the Trash. Put it back and Chronoframe will use it again."
        )
        XCTAssertEqual(
            setupModel().readinessMessage,
            "“Gamma” is in the Trash. Put it back or remove it from the list to see a preview."
        )
        XCTAssertFalse(appState.canStartRun)

        // And that is what happens.
        harness.folderAccessService.resolvedBookmarks = [:]
        await appState.recheckSourceReachability()
        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Alpha", "Beta", "Gamma"])
        XCTAssertTrue(appState.canStartRun)
    }

    /// A folder that isn't kept in the list does have to be chosen again.
    func testATrashedFolderThatIsNotListedAsksToBeChosenAgain() {
        XCTAssertEqual(
            UnreachableSourceText.trashedMessage(path: "/Users/someone/Library", isListed: false),
            "“Library” is in the Trash, so Chronoframe stopped using it. Put it back, then choose it again."
        )
    }

    func testReconnectingTheFolderUnblocks() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: true)

        harness.folderAccessService.bookmarkResolutionFailures = []
        await appState.recheckSourceReachability()

        XCTAssertTrue(harness.setupStore.unreachableSources.isEmpty)
        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Alpha", "Beta", "Gamma"])
        XCTAssertTrue(appState.canStartRun)
    }

    /// Back, but now overlapping the destination: it can't join the run, and it
    /// must not vanish from the screen either.
    func testAReturningFolderThatCannotJoinTheListStaysListed() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: true)
        harness.setupStore.destinationPath = try makeFolder("Gamma/Organized").path

        harness.folderAccessService.bookmarkResolutionFailures = []
        await appState.recheckSourceReachability()

        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Gamma"])
        XCTAssertFalse(appState.canStartRun)
    }

    func testAFolderThatGoesAwayWhileTheAppIsOpenBlocksThePreview() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: false)

        try FileManager.default.removeItem(at: root.appendingPathComponent("Gamma"))
        await appState.startPreview()

        XCTAssertTrue(harness.engine.preflightConfigurations.isEmpty)
        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Alpha", "Beta"])
        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Gamma"])
        XCTAssertEqual(
            appState.transientErrorMessage,
            "“Gamma” can't be reached. Reconnect it or remove it from the list to see a preview."
        )
    }

    /// One plain folder is saved on its own, not in the folder list.
    func testTheOnlyFolderIsListedAsUnreachableAndBlocks() async throws {
        let missing = root.appendingPathComponent("Card", isDirectory: true)
        harness.preferencesStore.lastManualSourcePath = missing.path
        harness.preferencesStore.lastManualDestinationPath = try makeFolder("Library").path

        let appState = harness.makeAppState()

        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Card"])
        XCTAssertEqual(harness.setupStore.sourcePath, "")
        XCTAssertFalse(appState.canStartRun)

        await appState.removeUnreachableSource(harness.setupStore.unreachableSources[0])

        XCTAssertTrue(harness.setupStore.unreachableSources.isEmpty)
        XCTAssertEqual(harness.preferencesStore.lastManualSourcePath, "")
    }

    /// A single folder on an unplugged drive: its saved bookmark no longer
    /// resolves, and it comes back when the drive does.
    func testTheOnlyFolderComesBackWhenItsDriveDoes() async throws {
        let card = try makeFolder("Card")
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.source", path: "/Volumes/NotConnected/Card", data: Data([0x01]))
        )
        harness.preferencesStore.lastManualSourcePath = "/Volumes/NotConnected/Card"
        harness.preferencesStore.lastManualDestinationPath = try makeFolder("Library").path
        harness.folderAccessService.bookmarkResolutionFailures = ["manual.source"]

        let appState = harness.makeAppState()
        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Card"])
        XCTAssertFalse(appState.canStartRun)

        harness.folderAccessService.bookmarkResolutionFailures = []
        harness.folderAccessService.resolvedBookmarks["manual.source"] = ResolvedFolderBookmark(
            url: card,
            refreshedBookmark: nil
        )
        await appState.recheckSourceReachability()

        XCTAssertTrue(harness.setupStore.unreachableSources.isEmpty)
        XCTAssertEqual(harness.setupStore.sourcePath, card.path)
        XCTAssertTrue(appState.canStartRun)
    }

    func testSeveralUnreachableFoldersAreAllNamed() {
        let folders = [
            UnreachableSourceFolder(path: "/Volumes/Card/DCIM"),
            UnreachableSourceFolder(path: "/Users/someone/Old Phone", isInTrash: true),
        ]

        XCTAssertEqual(
            UnreachableSourceText.blockMessage(folders),
            "These folders can't be reached: DCIM, Old Phone. Reconnect them or remove them from the list to see a preview."
        )
        XCTAssertEqual(UnreachableSourceText.badge(folders), "Folders can't be reached")
        XCTAssertEqual(
            UnreachableSourceText.nextStep(folders),
            "Reconnect or remove the folders that can't be reached"
        )
        XCTAssertNil(UnreachableSourceText.blockMessage([]))
    }

    func testAProfileReadsItsOwnFolderSoTheHiddenListBlocksNothing() {
        harness.setupStore.setUnreachableSources([UnreachableSourceFolder(path: "/Volumes/Card")])
        harness.setupStore.selectedProfileName = "travel"

        XCTAssertTrue(harness.setupStore.blockingUnreachableSources.isEmpty)
    }

    func testRunScreenNamesTheFolder() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: true)

        let model = RunWorkspaceModel(
            runSessionStore: harness.runSessionStore,
            runLogStore: harness.runLogStore,
            historyStore: harness.historyStore,
            canStartRun: appState.canStartRun,
            blockedSourceMessage: appState.unreachableSourceMessage
        )

        XCTAssertEqual(model.heroState.title, "Folder can't be reached")
        XCTAssertEqual(model.heroState.message, appState.unreachableSourceMessage)
        XCTAssertEqual(model.heroState.primaryAction, .setup)
    }

    func testGermanWording() throws {
        try requireCompiledGermanStrings()
        let german = try XCTUnwrap(
            AppLocalization.resourceBundle.path(forResource: "de", ofType: "lproj").flatMap(Bundle.init(path:))
        )
        for key in [
            "Chronoframe is still checking your folders.",
            "That change wasn't made because a copy or preview is running.",
            "Your folders or settings changed while Chronoframe was checking them. Preview again before copying.",
            "Not read inside “%@”",
            "Folder won't be read",
            "Folders won't be read",
            "Not read",
            "Remove “%@” or the folder that contains it",
            "Remove the folders that won't be read",
            "Remove the folder that won't be read first",
            "“%@” is hidden or inside a package, so reading “%@” skips it. Remove it from the list to see a preview.",
            "These folders are hidden or inside a package, so they are skipped: %@. Remove them from the list to see a preview.",
            "Can't be reached",
            "Can't be reached. It is in the Trash.",
            "Folder can't be reached",
            "Folders can't be reached",
            "Reconnect or remove “%@”",
            "Reconnect or remove the folders that can't be reached",
            "Reconnect or remove the folder that can't be reached first",
            "“%@” is in the Trash. Put it back or remove it from the list to see a preview.",
            "“%@” is in the Trash. Put it back and Chronoframe will use it again.",
            "“%@” can't be reached. Reconnect it or remove it from the list to see a preview.",
            "These folders can't be reached: %@. Reconnect them or remove them from the list to see a preview.",
            "Overlaps the destination",
            "Folder overlaps the destination",
            "Folders overlap the destination",
            "Folders need attention",
            "Needs attention",
            "Remove “%@” or choose another destination",
            "Remove the folders that overlap or choose another destination",
            "Reconnect or remove the folders that can't be used",
            "Remove the overlapping folder or choose another destination first",
            "“%@” overlaps the destination. Remove it from the list or choose another destination to see a preview.",
            "These folders overlap the destination: %@. Remove them from the list or choose another destination to see a preview.",
        ] {
            XCTAssertNotEqual(german.localizedString(forKey: key, value: nil, table: nil), key, key)
        }
    }

    /// A profile holds one folder, so it must not be saved while an
    /// unreachable one is listed: selecting it would drop that folder and
    /// clear the block.
    func testSavingAProfileIsRefusedWhileAnUnreachableFolderIsListed() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: true)
        await appState.removeSourceItem(harness.setupStore.sourceItems[1])
        // Gamma's saved entry moved up a place, and it is still away.
        harness.folderAccessService.bookmarkResolutionFailures.insert("manual.sourceItem.1")

        harness.setupStore.newProfileName = "Trip"
        appState.saveCurrentPathsAsProfile()

        XCTAssertFalse(harness.setupStore.usingProfile)
        XCTAssertNil(harness.preferencesStore.bookmark(for: "profile.Trip.source"))
        XCTAssertEqual(
            appState.transientErrorMessage,
            "A saved profile holds one folder. Keep this list as it is (Chronoframe remembers it), or remove the extra folders to save a profile."
        )
        XCTAssertFalse(appState.canStartRun)
        await appState.startPreview()
        XCTAssertTrue(harness.engine.preflightConfigurations.isEmpty)
    }

    /// `manual.source` can still name a single folder used before the list.
    func testAProfileNeverTakesAnOlderFoldersAuthorization() async throws {
        let old = try makeFolder("Old")
        harness.preferencesStore.storeBookmark(FolderBookmark(key: "manual.source", path: old.path, data: Data([1])))
        harness.preferencesStore.lastManualSourcePath = old.path
        let folders = try ["Alpha", "Gamma"].map(makeFolder)
        for (index, folder) in folders.enumerated() {
            harness.preferencesStore.storeBookmark(FolderBookmark(
                key: "manual.sourceItem.\(index)",
                path: folder.path,
                data: Data(folder.path.utf8)
            ))
        }
        harness.preferencesStore.manualSourceItemPaths = folders.map(\.path)
        harness.preferencesStore.lastManualDestinationPath = try makeFolder("Library").path
        harness.folderAccessService.bookmarkResolutionFailures = ["manual.sourceItem.1"]
        let appState = harness.makeAppState()
        let restored = await waitForCondition { self.harness.setupStore.sourceItems.count == 1 }
        XCTAssertTrue(restored)
        await appState.removeUnreachableSource(harness.setupStore.unreachableSources[0])

        harness.setupStore.newProfileName = "Trip"
        appState.saveCurrentPathsAsProfile()

        XCTAssertEqual(harness.setupStore.selectedProfileName, "Trip")
        XCTAssertEqual(Self.name(harness.setupStore.sourcePath), "Alpha")
        XCTAssertEqual(
            harness.preferencesStore.bookmark(for: "profile.Trip.source").map { Self.name($0.path) },
            "Alpha"
        )
    }

    /// Moved into the destination while the app was closed: it can't join the
    /// list, and launch must not leave it out quietly.
    func testAFolderThatCannotJoinTheListAtLaunchStaysListedAndBlocks() async throws {
        let moved = try makeFolder("Library/Gamma")
        harness.folderAccessService.resolvedBookmarks["manual.sourceItem.2"] = ResolvedFolderBookmark(
            url: moved,
            refreshedBookmark: nil
        )
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: false, expectedReachable: 2)

        let listed = await waitForCondition { self.harness.setupStore.unreachableSources.map(\.name) == ["Gamma"] }
        XCTAssertTrue(listed)
        XCTAssertFalse(appState.canStartRun)
        await appState.startPreview()
        XCTAssertTrue(harness.engine.preflightConfigurations.isEmpty)
    }

    /// A folder now inside another listed one is read through its parent.
    func testAFolderInsideAListedOneAtLaunchIsDropped() async throws {
        let inside = try makeFolder("Alpha/Gamma")
        harness.folderAccessService.resolvedBookmarks["manual.sourceItem.2"] = ResolvedFolderBookmark(
            url: inside,
            refreshedBookmark: nil
        )
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: false, expectedReachable: 2)

        XCTAssertTrue(harness.setupStore.unreachableSources.isEmpty)
        XCTAssertTrue(appState.canStartRun)
    }

    /// Adding a folder moves the unreachable entry to a later saved key. A
    /// refreshed bookmark written when it returns must follow it there.
    func testAReturningFolderNeverOverwritesAFolderAddedWhileItWasAway() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: true)
        await appState.addSourceItems([try makeFolder("Delta")])

        returnGamma(staleUnderKeys: ["manual.sourceItem.2", "manual.sourceItem.3"])
        await appState.recheckSourceReachability()

        XCTAssertEqual(savedFolderNames(), ["Alpha", "Beta", "Delta", "Gamma"])
    }

    func testAReturningFolderKeepsItsKeyAfterAnEntryBeforeItIsRemoved() async throws {
        harness.folderAccessService.bookmarkResolutionFailures = ["manual.sourceItem.1"]
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: true, expectedReachable: 1)
        let beta = try XCTUnwrap(harness.setupStore.unreachableSources.first { $0.name == "Beta" })
        await appState.removeUnreachableSource(beta)

        returnGamma(staleUnderKeys: ["manual.sourceItem.1", "manual.sourceItem.2"])
        await appState.recheckSourceReachability()

        XCTAssertEqual(savedFolderNames(), ["Alpha", "Gamma"])
    }

    /// A folder chosen again while no bookmark can be written keeps the one
    /// already saved for it.
    func testAFailedBookmarkWriteKeepsTheSavedOne() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: false)
        let beta = harness.setupStore.sourceItems[1]
        let saved = try XCTUnwrap(harness.preferencesStore.bookmark(for: "manual.sourceItem.1"))
        harness.folderAccessService.bookmarkCreationFailures["manual.source"] = CocoaError(.fileNoSuchFile)

        await appState.selectSourceFolder(beta)

        XCTAssertEqual(harness.preferencesStore.bookmark(for: "manual.source")?.path, beta.path)
        XCTAssertEqual(harness.preferencesStore.bookmark(for: "manual.source")?.data, saved.data)
        XCTAssertTrue(harness.preferencesStore.bookmarkKeys(withPrefix: "manual.sourceItem.").isEmpty)
    }

    func testAddingAFolderFirstNoticesOneThatHasGone() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: false)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Gamma"))

        await appState.addSourceItems([try makeFolder("Delta")])

        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Alpha", "Beta", "Delta"])
        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Gamma"])
        XCTAssertEqual(savedFolderNames(), ["Alpha", "Beta", "Delta", "Gamma"])
        XCTAssertFalse(appState.canStartRun)
    }

    func testRemovingAFolderFirstNoticesOneThatHasGone() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: false)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Gamma"))

        await appState.removeSourceItem(harness.setupStore.sourceItems[0])

        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Beta"])
        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Gamma"])
        XCTAssertEqual(savedFolderNames(), ["Beta", "Gamma"])
    }

    /// The row the person clicked turned out to be gone.
    func testRemovingAFolderThatHasJustGoneRemovesIt() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: false)
        let gamma = harness.setupStore.sourceItems[2]
        try FileManager.default.removeItem(at: root.appendingPathComponent("Gamma"))

        await appState.removeSourceItem(gamma)

        XCTAssertTrue(harness.setupStore.unreachableSources.isEmpty)
        XCTAssertEqual(savedFolderNames(), ["Alpha", "Beta"])
        XCTAssertEqual(harness.preferencesStore.manualSourceItemPaths.map(Self.name), ["Alpha", "Beta"])
    }

    func testASavedPathWithoutABookmarkIsListedAtLaunch() async throws {
        let folders = try ["Alpha", "Beta", "Gamma"].map(makeFolder)
        for (index, folder) in folders.prefix(2).enumerated() {
            harness.preferencesStore.storeBookmark(
                FolderBookmark(key: "manual.sourceItem.\(index)", path: folder.path, data: Data([1]))
            )
        }
        harness.preferencesStore.manualSourceItemPaths = folders.map(\.path)
        harness.preferencesStore.lastManualDestinationPath = try makeFolder("Library").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folders[2].path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folders[2].path)
            try? FileManager.default.removeItem(at: folders[2])
        }

        let appState = harness.makeAppState()
        let restored = await waitForCondition { self.harness.setupStore.sourceItems.count == 2 }
        XCTAssertTrue(restored)

        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Gamma"])
        XCTAssertFalse(appState.canStartRun)

        // And it stays through an edit and a relaunch until it is removed.
        await appState.removeSourceItem(harness.setupStore.sourceItems[0])
        XCTAssertEqual(savedFolderNames(), ["Beta", "Gamma"])
    }

    /// A moved folder gets a refreshed bookmark; its old path is not a second,
    /// unauthorized folder.
    func testAMovedFolderIsNotAlsoListedUnderItsOldPath() async throws {
        let moved = try makeFolder("Gamma moved")
        harness.folderAccessService.resolvedBookmarks["manual.sourceItem.2"] = ResolvedFolderBookmark(
            url: moved,
            refreshedBookmark: FolderBookmark(key: "manual.sourceItem.2", path: moved.path, data: Data([9]))
        )

        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: false)

        XCTAssertTrue(harness.setupStore.unreachableSources.isEmpty)
        XCTAssertTrue(appState.canStartRun)
        XCTAssertEqual(
            harness.preferencesStore.manualSourceItemPaths.map(Self.name),
            ["Alpha", "Beta", "Gamma moved"]
        )
    }

    /// Back, but overlapping the destination: it says so (not "reconnect"),
    /// alerts once, and leaves the preview alone on later checks.
    func testAnOverlappingFolderIsReportedOnceInItsOwnWords() async throws {
        let moved = try makeFolder("Library/Gamma")
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: true)
        harness.folderAccessService.bookmarkResolutionFailures = []
        harness.folderAccessService.resolvedBookmarks["manual.sourceItem.2"] = ResolvedFolderBookmark(
            url: moved,
            refreshedBookmark: nil
        )

        await appState.recheckSourceReachability()

        XCTAssertEqual(
            appState.transientErrorMessage,
            "“Gamma” and the destination overlap. Choose a destination outside the folders you are organizing; nothing was changed."
        )
        let folder = try XCTUnwrap(harness.setupStore.unreachableSources.first)
        XCTAssertEqual(UnreachableSourceText.rowStatus(folder), "Overlaps the destination")
        XCTAssertEqual(
            appState.unreachableSourceMessage,
            "“Gamma” overlaps the destination. Remove it from the list or choose another destination to see a preview."
        )
        let model = setupModel()
        XCTAssertEqual(model.heroBadgeTitle, "Folder overlaps the destination")
        XCTAssertEqual(model.sourceSummaryValue, "Overlaps the destination")
        XCTAssertEqual(model.nextStepSummary, "Remove “Gamma” or choose another destination")

        let stagedPath = harness.setupStore.sourcePath
        appState.transientErrorMessage = nil
        await appState.recheckSourceReachability()

        XCTAssertNil(appState.transientErrorMessage)
        XCTAssertEqual(harness.setupStore.sourcePath, stagedPath, "An unchanged list is not rebuilt")
        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Gamma"])
    }

    func testChoosingAnotherDestinationBringsAnOverlappingFolderBack() async throws {
        let moved = try makeFolder("Library/Gamma")
        harness.folderAccessService.resolvedBookmarks["manual.sourceItem.2"] = ResolvedFolderBookmark(
            url: moved,
            refreshedBookmark: nil
        )
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: false, expectedReachable: 2)
        let listed = await waitForCondition { !self.harness.setupStore.unreachableSources.isEmpty }
        XCTAssertTrue(listed)

        await appState.selectDestinationFolder(try makeFolder("Other Library"))

        XCTAssertTrue(harness.setupStore.unreachableSources.isEmpty)
        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Alpha", "Beta", "Gamma"])
        XCTAssertTrue(appState.canStartRun)
    }

    func testAFolderThatReturnsInsideAListedOneIsDropped() async throws {
        let inside = try makeFolder("Alpha/Gamma")
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: true)
        harness.folderAccessService.bookmarkResolutionFailures = []
        harness.folderAccessService.resolvedBookmarks["manual.sourceItem.2"] = ResolvedFolderBookmark(
            url: inside,
            refreshedBookmark: nil
        )

        await appState.recheckSourceReachability()

        XCTAssertTrue(harness.setupStore.unreachableSources.isEmpty)
        XCTAssertNil(appState.transientErrorMessage)
        XCTAssertTrue(appState.canStartRun)
    }

    func testOverlapWordingForSeveralAndForAMix() {
        let overlapping = [
            UnreachableSourceFolder(path: "/a/One", overlapsDestination: true),
            UnreachableSourceFolder(path: "/a/Two", overlapsDestination: true),
        ]
        XCTAssertEqual(
            UnreachableSourceText.blockMessage(overlapping),
            "These folders overlap the destination: One, Two. Remove them from the list or choose another destination to see a preview."
        )
        XCTAssertEqual(UnreachableSourceText.badge(overlapping), "Folders overlap the destination")

        let mixed = [overlapping[0], UnreachableSourceFolder(path: "/Volumes/Card")]
        XCTAssertEqual(
            UnreachableSourceText.blockMessage(mixed),
            "“Card” can't be reached. Reconnect it or remove it from the list to see a preview. “One” overlaps the destination. Remove it from the list or choose another destination to see a preview."
        )
        XCTAssertEqual(UnreachableSourceText.badge(mixed), "Folders need attention")
        XCTAssertEqual(UnreachableSourceText.nextStep(mixed), "Reconnect or remove the folders that can't be used")
    }

    /// A sleeping share can take long to answer. The window keeps working
    /// while it does, and the answer is applied when it arrives.
    func testTheReachabilityCheckDoesNotHoldTheMainActor() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: false)
        let probe = holdFirstProbe(of: appState)

        let check = Task { await appState.recheckSourceReachability() }
        await probe.waitUntilAsked()
        XCTAssertEqual(harness.setupStore.sourceItems.count, 3)

        try FileManager.default.removeItem(at: root.appendingPathComponent("Gamma"))
        await probe.answer(absent: "Gamma")
        await check.value

        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Gamma"])
    }

    func testALateAnswerDoesNotBringBackARemovedFolder() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: true)
        let probe = holdFirstProbe(of: appState)
        let check = Task { await appState.recheckSourceReachability() }
        await probe.waitUntilAsked()

        await appState.removeUnreachableSource(harness.setupStore.unreachableSources[0])
        harness.folderAccessService.bookmarkResolutionFailures = []
        await probe.answer(absent: nil)
        await check.value

        XCTAssertTrue(harness.setupStore.unreachableSources.isEmpty)
        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Alpha", "Beta"])
        XCTAssertEqual(savedFolderNames(), ["Alpha", "Beta"])
    }

    func testAnOlderAnswerIsIgnoredAfterANewerOne() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: false)
        let probe = holdFirstProbe(of: appState)
        let older = Task { await appState.recheckSourceReachability() }
        await probe.waitUntilAsked()

        await appState.recheckSourceReachability()
        // From here only the older answer ("Alpha is gone"), if it were
        // applied, would look Alpha up again and find its bookmark broken.
        harness.folderAccessService.bookmarkResolutionFailures = ["manual.sourceItem.0"]
        await probe.answer(absent: "Alpha")
        await older.value

        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Alpha", "Beta", "Gamma"])
    }

    /// The preview can go stale while the check waits.
    func testCopyLooksAgainAfterAWaitForTheCheck() async throws {
        let appState = try await launchWithThreeSavedFolders(thirdFailsToResolve: false)
        let probe = holdFirstProbe(of: appState)
        let copy = Task { await appState.startTransfer() }
        await probe.waitUntilAsked()

        appState.previewReviewStore.markStale()
        await probe.answer(absent: nil)
        await copy.value

        XCTAssertTrue(harness.engine.preflightConfigurations.isEmpty)
        XCTAssertEqual(
            appState.transientErrorMessage,
            "Rebuild the preview before copying so Chronoframe copies exactly the corrected plan."
        )
    }

    // MARK: - Fixtures

    private func holdFirstProbe(of appState: AppState) -> HeldProbe {
        let probe = HeldProbe(holding: harness.setupStore.sourceItems.count + harness.setupStore.unreachableSources.count)
        // Only the test answers, however long the runner stalls.
        appState.sourceProbeTimeout = .seconds(60)
        appState.sourcePresenceProbe = { path in await probe.isPresent(path) }
        return probe
    }

    /// Gamma resolves again, with a stale bookmark that gets rewritten.
    private func returnGamma(staleUnderKeys keys: [String]) {
        let gamma = root.appendingPathComponent("Gamma")
        harness.folderAccessService.bookmarkResolutionFailures = []
        for key in keys {
            harness.folderAccessService.resolvedBookmarks[key] = ResolvedFolderBookmark(
                url: gamma,
                refreshedBookmark: FolderBookmark(key: key, path: gamma.path, data: Data([9]))
            )
        }
    }

    /// The names saved under the folder-list keys, in key order.
    private func savedFolderNames() -> [String] {
        harness.preferencesStore.bookmarkKeys(withPrefix: "manual.sourceItem.")
            .sorted()
            .compactMap { harness.preferencesStore.bookmark(for: $0).map { Self.name($0.path) } }
    }

    private static func name(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    private func makeFolder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func setupModel() -> SetupScreenModel {
        SetupScreenModel(
            setupStore: harness.setupStore,
            preferencesStore: harness.preferencesStore,
            isRunInProgress: false
        )
    }

    /// Saves three source folders and a destination, then launches the app.
    private func launchWithThreeSavedFolders(
        thirdFailsToResolve: Bool,
        expectedReachable: Int? = nil
    ) async throws -> AppState {
        let folders = try ["Alpha", "Beta", "Gamma"].map(makeFolder)
        let destination = try makeFolder("Library")
        for (index, folder) in folders.enumerated() {
            let key = "manual.sourceItem.\(index)"
            harness.preferencesStore.storeBookmark(
                FolderBookmark(key: key, path: folder.path, data: Data(folder.path.utf8))
            )
        }
        harness.preferencesStore.manualSourceItemPaths = folders.map(\.path)
        harness.preferencesStore.lastManualDestinationPath = destination.path
        if thirdFailsToResolve {
            harness.folderAccessService.bookmarkResolutionFailures.insert("manual.sourceItem.2")
        }

        let appState = harness.makeAppState()
        let expected = expectedReachable ?? (thirdFailsToResolve ? 2 : 3)
        let restored = await waitForCondition { self.harness.setupStore.sourceItems.count == expected }
        XCTAssertTrue(restored)
        return appState
    }
}

/// Holds the first presence check, one answer per listed folder, until the test
/// answers it; later checks read the disk.
actor HeldProbe {
    private let count: Int
    private var asked = 0
    private var held: [(path: String, answer: CheckedContinuation<Bool, Never>)] = []

    init(holding count: Int) {
        self.count = count
    }

    func isPresent(_ path: String) async -> Bool {
        guard asked < count else { return FileManager.default.fileExists(atPath: path) }
        asked += 1
        return await withCheckedContinuation { held.append((path, $0)) }
    }

    /// Fails, rather than hanging, when the check never comes.
    func waitUntilAsked(file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 where held.count < count {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        if held.count < count {
            XCTFail("The folders were never checked", file: file, line: line)
        }
    }

    func answer(absent name: String?) {
        for folder in held {
            folder.answer.resume(returning: URL(fileURLWithPath: folder.path).lastPathComponent != name)
        }
        held = []
    }
}
