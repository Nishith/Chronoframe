#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import AppKit
import Foundation
import XCTest
@testable import ChronoframeApp

/// A real (temporary) dedupe folder, an injected rules store and an `AppState` wired to both.
@MainActor
final class ProtectedFoldersRig {
    let harness = AppStateHarness()
    let scratch: URL
    let root: URL
    let outside: URL
    let rulesDirectory: URL
    let rulesStore: DeduplicateFolderRulesFileStore
    let appState: AppState

    var bestOf: URL { root.appendingPathComponent("Albums/Best Of", isDirectory: true) }
    var other: URL { root.appendingPathComponent("Albums/Other", isDirectory: true) }

    /// `wrapRulesStore` lets a test observe the store the app reads (the rig's own
    /// `rulesStore` still writes the same files).
    init(
        wrapRulesStore: (DeduplicateFolderRulesFileStore, MockFolderAccessService) -> any DeduplicateFolderRulesStoring = { store, _ in store }
    ) throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProtectedFoldersRig-\(UUID().uuidString)", isDirectory: true)
        root = scratch.appendingPathComponent("Library", isDirectory: true)
        outside = scratch.appendingPathComponent("Elsewhere", isDirectory: true)
        rulesDirectory = scratch.appendingPathComponent("rules", isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root.appendingPathComponent("Albums/Best Of"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: root.appendingPathComponent("Albums/Other"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: true)
        rulesStore = DeduplicateFolderRulesFileStore(directory: rulesDirectory)
        harness.preferencesStore.lastDeduplicateDestinationPath = root.path
        appState = AppState(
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
            guardianStore: harness.makeGuardianStore(),
            verifyStore: harness.makeVerifyStore(),
            deduplicateFolderRulesStore: wrapRulesStore(rulesStore, harness.folderAccessService),
            folderAccessService: harness.folderAccessService,
            finderService: harness.finderService,
            profilesRepository: harness.repository,
            performInitialBootstrap: false,
            restoreBookmarksDuringBootstrap: false,
            volumeClassifier: AppStateHarness.localClassifier
        )
    }

    /// Removes only what this rig created.
    func tearDown() {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// The absolute path the resolver produces for a relative folder.
    func absolutePath(_ relativePath: String) -> String {
        root.appendingPathComponent(relativePath).standardizedFileURL.path
    }

    func saveRules(_ relativePaths: [String]) throws {
        try rulesStore.save(DeduplicateFolderRules(
            folderPath: root.standardizedFileURL.path,
            protectedRelativePaths: relativePaths,
            savedAt: Date(timeIntervalSince1970: 1_700_000_000)
        ))
    }

    /// Writes a file where the rules live that cannot be decoded, for `folder` (the rig's root by default).
    func writeUnreadableRulesFile(for folder: URL? = nil) throws {
        let folderPath = (folder ?? root).path
        try FileManager.default.createDirectory(at: rulesDirectory, withIntermediateDirectories: true)
        // Where the store reads the list: under the folder's identity when it can be read.
        let name = DeduplicateFolderRulesFileStore.folderIdentityKey(for: folderPath).map { "id-\($0)" }
            ?? DeduplicateReviewKeys.folderKey(for: folderPath)
        let file = rulesDirectory.appendingPathComponent(name).appendingPathExtension("json")
        try Data("{ not json".utf8).write(to: file)
    }

    func model(status: DeduplicateSessionStore.Status? = nil) -> ProtectedFoldersCardModel {
        ProtectedFoldersCardModel(
            rules: appState.deduplicateFolderRules,
            rootPath: appState.deduplicateFolderRulesRootPath,
            status: status ?? appState.deduplicateSessionStore.status
        )
    }
}

@MainActor
final class ProtectedFoldersCardModelTests: XCTestCase {
    private func makeRig() throws -> ProtectedFoldersRig {
        let rig = try ProtectedFoldersRig()
        addTeardownBlock { @MainActor in rig.tearDown() }
        return rig
    }

    func testAddFolderOutsideTheRootShowsTheOutsideRootMessage() throws {
        let rig = try makeRig()
        rig.appState.refreshDeduplicateFolderRules()

        rig.appState.addProtectedFolder(rig.outside)

        XCTAssertEqual(rig.appState.transientErrorMessage, "Choose a folder inside the one you're cleaning up.")
        XCTAssertEqual(rig.rulesStore.load(folderPath: rig.root.path), .none, "A refused folder is never saved")
        XCTAssertTrue(rig.appState.deduplicateFolderRules.protectedFolders.isEmpty)

        rig.appState.transientErrorMessage = nil
        rig.appState.addProtectedFolder(rig.root)
        XCTAssertEqual(rig.appState.transientErrorMessage, "That's the folder you're cleaning up. Choose a folder inside it.")

        rig.appState.transientErrorMessage = nil
        rig.appState.addProtectedFolder(rig.root.appendingPathComponent("missing", isDirectory: true))
        XCTAssertEqual(rig.appState.transientErrorMessage, "That isn't a folder.")
        XCTAssertEqual(rig.rulesStore.load(folderPath: rig.root.path), .none)
    }

    func testAddingAndRemovingUpdatesRulesStoreAndSessionStore() throws {
        let rig = try makeRig()
        let session = rig.appState.deduplicateSessionStore
        let protectedFile = rig.absolutePath("Albums/Best Of/IMG_1.jpg")
        XCTAssertFalse(session.isProtected(path: protectedFile))

        rig.appState.addProtectedFolder(rig.bestOf)

        XCTAssertNil(rig.appState.transientErrorMessage)
        guard case let .loaded(saved) = rig.rulesStore.load(folderPath: rig.root.path) else {
            return XCTFail("The folder must be saved in the rules store")
        }
        XCTAssertEqual(saved.protectedRelativePaths, ["Albums/Best Of"])
        XCTAssertEqual(rig.appState.deduplicateFolderRules.protectedFolders, [rig.absolutePath("Albums/Best Of")])
        XCTAssertTrue(session.isProtected(path: protectedFile), "The session store protects the folder at once")
        XCTAssertEqual(rig.model().rows.map(\.relativePath), ["Albums/Best Of"])

        // Adding the same folder again says so and changes nothing.
        rig.appState.addProtectedFolder(rig.bestOf)
        XCTAssertEqual(rig.appState.transientErrorMessage, "That folder is already protected.")
        rig.appState.transientErrorMessage = nil

        rig.appState.removeProtectedFolder(relativePath: "Albums/Best Of")

        XCTAssertEqual(rig.rulesStore.load(folderPath: rig.root.path), .none, "An empty list removes the file")
        XCTAssertTrue(rig.appState.deduplicateFolderRules.protectedFolders.isEmpty)
        XCTAssertFalse(session.isProtected(path: protectedFile))
        XCTAssertNil(session.protectionBlock)
        XCTAssertTrue(rig.model().rows.isEmpty)
    }

    func testSavingFailureKeepsTheListUnchangedAndSaysSo() throws {
        let rig = try makeRig()
        try rig.saveRules(["Albums/Best Of"])
        rig.appState.refreshDeduplicateFolderRules()
        // A read-only rules directory makes every save fail; the permission is restored for teardown.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: rig.rulesDirectory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rig.rulesDirectory.path) }

        rig.appState.addProtectedFolder(rig.other)

        XCTAssertEqual(
            rig.appState.transientErrorMessage,
            "We couldn't save your list of protected folders. Nothing was changed."
        )
        XCTAssertEqual(rig.appState.deduplicateFolderRules.protectedFolders, [rig.absolutePath("Albums/Best Of")])
        XCTAssertEqual(rig.model(status: .idle).rows.map(\.relativePath), ["Albums/Best Of"])
    }

    func testRemoveIsOnlyOfferedWhenIdle() async throws {
        let rig = try makeRig()
        try rig.saveRules(["Albums/Best Of"])
        rig.appState.refreshDeduplicateFolderRules()

        XCTAssertTrue(rig.model(status: .idle).canRemove)
        XCTAssertTrue(rig.model(status: .idle).canAdd)
        for status in [DeduplicateSessionStore.Status.scanning, .readyToReview, .committing, .completed, .reverting] {
            XCTAssertFalse(rig.model(status: status).canRemove, "Remove is not offered while \(status)")
        }
        XCTAssertFalse(rig.model(status: .scanning).canAdd, "The card is disabled while scanning")
        XCTAssertFalse(rig.model(status: .committing).canAdd, "The card is disabled while committing")

        // The action itself refuses too, so a stale button cannot loosen protection mid-run.
        rig.harness.deduplicateEngine.holdScanOpen = true
        rig.appState.startDeduplicateScan()
        let scanning = await waitForCondition { rig.harness.deduplicateSessionStore.status == .scanning }
        XCTAssertTrue(scanning)

        rig.appState.removeProtectedFolder(relativePath: "Albums/Best Of")

        XCTAssertEqual(rig.appState.deduplicateFolderRules.protectedFolders, [rig.absolutePath("Albums/Best Of")])
        if case let .loaded(rules) = rig.rulesStore.load(folderPath: rig.root.path) {
            XCTAssertEqual(rules.protectedRelativePaths, ["Albums/Best Of"])
        } else {
            XCTFail("The rules file must be untouched while a scan runs")
        }
        rig.harness.deduplicateEngine.finishHeldScan()
    }

    func testUnreadableListOffersStartANewListNotRows() throws {
        let rig = try makeRig()
        try rig.writeUnreadableRulesFile()

        rig.appState.refreshDeduplicateFolderRules()

        XCTAssertEqual(rig.appState.deduplicateFolderRules.problems, [.unreadable])
        XCTAssertNotNil(rig.appState.deduplicateSessionStore.protectionBlock)
        let model = rig.model(status: .idle)
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertTrue(model.showsStartNewList)
        XCTAssertTrue(model.canStartNewList)
        XCTAssertFalse(model.showsAddFolder, "A new folder is not added on top of a list that cannot be read")
        XCTAssertFalse(model.canRemove)
        XCTAssertFalse(rig.model(status: .scanning).canStartNewList)

        // A readable list never offers it.
        let readable = ProtectedFoldersCardModel(
            rules: ResolvedDeduplicateFolderRules(protectedFolders: [rig.absolutePath("Albums/Best Of")], preferredFolders: [], problems: []),
            rootPath: rig.root.path,
            status: .idle
        )
        XCTAssertFalse(readable.showsStartNewList)
        XCTAssertTrue(readable.showsAddFolder)
        XCTAssertEqual(readable.rows.map(\.relativePath), ["Albums/Best Of"])
    }

    /// Library A has a saved list; the current Deduplicate folder is B, on a drive that is not plugged in.
    private func pointAtAnUnpluggedFolder(_ rig: ProtectedFoldersRig) throws -> URL {
        try rig.saveRules(["Albums/Best Of"])
        let unplugged = rig.scratch.appendingPathComponent("UnpluggedDrive/Photos", isDirectory: true)
        XCTAssertNil(DeduplicateFolderRulesFileStore.folderIdentityKey(for: unplugged.path))
        rig.harness.preferencesStore.lastDeduplicateDestinationPath = unplugged.path
        rig.appState.refreshDeduplicateFolderRules()
        return unplugged
    }

    // AGENTS-INVARIANT: 35
    func testUnreachableFolderBlocksRemovalButOffersNoStartNewList() throws {
        let rig = try makeRig()
        _ = try pointAtAnUnpluggedFolder(rig)

        XCTAssertEqual(rig.appState.deduplicateFolderRules.problems, [.rootUnreachable])
        XCTAssertEqual(rig.appState.deduplicateSessionStore.protectionBlock?.problems, [.rootUnreachable], "Removal stays blocked")
        let model = rig.model(status: .idle)
        XCTAssertTrue(model.isRootUnreachable)
        XCTAssertFalse(model.isUnreadable, "Another library's list is not a broken list for this folder")
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertFalse(model.showsStartNewList, "Start a New List would not fix an unplugged drive")
        XCTAssertFalse(model.canStartNewList)
        XCTAssertFalse(model.showsAddFolder)
        XCTAssertFalse(model.canAdd)
        XCTAssertFalse(model.canRemove)
        XCTAssertEqual(
            ProtectedFoldersCopy.blockNote(for: rig.appState.deduplicateFolderRules.problems),
            ProtectedFoldersCopy.blockedRootUnreachable
        )
    }

    // AGENTS-INVARIANT: 35
    func testResetAndAddAreRefusedForAnUnreachableFolderAndLeaveOtherListsAlone() throws {
        let rig = try makeRig()
        _ = try pointAtAnUnpluggedFolder(rig)

        rig.appState.resetProtectedFolders()

        XCTAssertEqual(
            rig.appState.transientErrorMessage,
            ProtectedFoldersCopy.blockedRootUnreachable,
            "Reset says why it did nothing, and does not report a failed save"
        )
        XCTAssertEqual(rig.appState.deduplicateFolderRules.problems, [.rootUnreachable])
        XCTAssertNotNil(rig.appState.deduplicateSessionStore.protectionBlock)

        rig.appState.transientErrorMessage = nil
        rig.appState.addProtectedFolder(rig.other)

        XCTAssertEqual(rig.appState.transientErrorMessage, ProtectedFoldersCopy.blockedRootUnreachable)
        XCTAssertEqual(rig.appState.deduplicateFolderRules.problems, [.rootUnreachable])
        guard case let .loaded(rules) = rig.rulesStore.load(folderPath: rig.root.path) else {
            return XCTFail("The reachable library's list must survive")
        }
        XCTAssertEqual(rules.protectedRelativePaths, ["Albums/Best Of"])
    }

    // AGENTS-INVARIANT: 35
    func testConfirmingStartANewListAfterTheDriveWentAwaySaysSoAndUpdatesTheCard() throws {
        let rig = try makeRig()
        try rig.saveRules(["Albums/Best Of"])
        let key = try XCTUnwrap(DeduplicateFolderRulesFileStore.folderIdentityKey(for: rig.root.path))
        let file = rig.rulesDirectory.appendingPathComponent("id-\(key).json")
        try Data("not a list".utf8).write(to: file)
        rig.appState.refreshDeduplicateFolderRules()
        XCTAssertTrue(rig.model(status: .idle).canStartNewList)

        // The drive goes away while the confirmation is open.
        try FileManager.default.moveItem(at: rig.root, to: rig.scratch.appendingPathComponent("Unplugged"))
        rig.appState.resetProtectedFolders()

        XCTAssertEqual(rig.appState.transientErrorMessage, ProtectedFoldersCopy.blockedRootUnreachable)
        XCTAssertFalse(rig.model(status: .idle).showsStartNewList, "The card no longer offers what cannot work")
        XCTAssertNotNil(rig.appState.deduplicateSessionStore.protectionBlock)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "Nothing is deleted for a folder out of reach")
    }

    func testMountingTheDriveUpdatesTheCardWithoutSwitchingApps() throws {
        let rig = try makeRig()
        try rig.saveRules(["Albums/Best Of"])
        let away = rig.scratch.appendingPathComponent("Unplugged")
        try FileManager.default.moveItem(at: rig.root, to: away)
        rig.appState.refreshDeduplicateFolderRules()
        XCTAssertTrue(rig.model(status: .idle).isRootUnreachable)

        try FileManager.default.moveItem(at: away, to: rig.root)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil)

        XCTAssertNil(rig.appState.deduplicateSessionStore.protectionBlock)
        XCTAssertEqual(rig.model(status: .idle).rows.map(\.relativePath), ["Albums/Best Of"])
    }

    func testPluggingTheFolderBackClearsTheBlock() throws {
        let rig = try makeRig()
        _ = try pointAtAnUnpluggedFolder(rig)
        XCTAssertNotNil(rig.appState.deduplicateSessionStore.protectionBlock)

        rig.harness.preferencesStore.lastDeduplicateDestinationPath = rig.root.path
        rig.appState.refreshDeduplicateFolderRules()

        XCTAssertNil(rig.appState.deduplicateSessionStore.protectionBlock)
        XCTAssertFalse(rig.model(status: .idle).isRootUnreachable)
        XCTAssertEqual(rig.model(status: .idle).rows.map(\.relativePath), ["Albums/Best Of"])
    }

    func testStartANewListRemovesTheFileAfterConfirmation() throws {
        let rig = try makeRig()
        try rig.writeUnreadableRulesFile()
        rig.appState.refreshDeduplicateFolderRules()

        XCTAssertEqual(ProtectedFoldersCopy.startNewListTitle, "Start a new list of protected folders?")
        XCTAssertEqual(ProtectedFoldersCopy.startNewListMessage, "Folders on the old list stop being protected.")
        XCTAssertEqual(rig.rulesStore.load(folderPath: rig.root.path), .unreadable, "Nothing happens before the person confirms")

        rig.appState.resetProtectedFolders()

        XCTAssertEqual(rig.rulesStore.load(folderPath: rig.root.path), .none)
        XCTAssertTrue(rig.appState.deduplicateFolderRules.problems.isEmpty)
        XCTAssertNil(rig.appState.deduplicateSessionStore.protectionBlock)
        XCTAssertFalse(rig.model(status: .idle).showsStartNewList)
    }

    func testResetIsRefusedForAReadableList() throws {
        let rig = try makeRig()
        try rig.saveRules(["Albums/Best Of"])
        rig.appState.refreshDeduplicateFolderRules()

        rig.appState.resetProtectedFolders()

        if case let .loaded(rules) = rig.rulesStore.load(folderPath: rig.root.path) {
            XCTAssertEqual(rules.protectedRelativePaths, ["Albums/Best Of"], "Reset is only for a list that cannot be read")
        } else {
            XCTFail("A readable list must survive a stray reset")
        }
    }

    func testAddFolderOpensThePanelInsideTheDedupeFolderAndProtectsThePick() throws {
        let rig = try makeRig()
        rig.harness.folderAccessService.nextChosenFolder = rig.other

        rig.appState.chooseProtectedFolder()

        XCTAssertEqual(rig.harness.folderAccessService.openingAtCalls.map(\.directory.path), [rig.root.path])
        XCTAssertEqual(rig.appState.deduplicateFolderRules.protectedFolders, [rig.absolutePath("Albums/Other")])

        // Cancelling the panel changes nothing.
        rig.harness.folderAccessService.nextChosenFolder = nil
        rig.appState.chooseProtectedFolder()
        XCTAssertEqual(rig.appState.deduplicateFolderRules.protectedFolders, [rig.absolutePath("Albums/Other")])
    }

    func testMissingAndUnavailableRowsCarryTheirStatusLine() throws {
        let rig = try makeRig()
        try rig.saveRules(["Albums/Best Of", "Gone"])
        rig.appState.refreshDeduplicateFolderRules()

        let rows = rig.model(status: .idle).rows
        XCTAssertEqual(rows.map(\.relativePath), ["Albums/Best Of", "Gone"])
        XCTAssertNil(rows[0].statusLine, "A healthy row has no status line")
        XCTAssertEqual(rows[1].statusLine, "Can't find this folder")

        let unavailable = ProtectedFoldersCardModel(
            rules: ResolvedDeduplicateFolderRules(
                protectedFolders: [rig.absolutePath("Locked")],
                preferredFolders: [],
                problems: [.protectedFolderUnavailable(relativePath: "Locked")]
            ),
            rootPath: rig.root.path,
            status: .idle
        )
        XCTAssertEqual(unavailable.rows.first?.statusLine, "Can't check this folder")
    }
}
