import Foundation
import XCTest
#if canImport(ChronoframeAppCore)
@testable import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
@testable import ChronoframeCore
#endif
@testable import ChronoframeApp

/// Each place the app comes back to a saved folder, entered where the person enters it, after
/// something has happened to the folder (chronoframe-planning#165, gap D). The same two rules
/// everywhere: a Trash path is never saved, and a folder that was moved is never saved at its new
/// place without saying so.
@MainActor
final class SavedFolderEntryPointTests: XCTestCase {
    private enum Fate: CaseIterable {
        case renamed, deleted, trashed
    }

    private var access: BookmarkingFolderAccess!
    private var first: HeadlessAppHarness!
    private var launches: [HeadlessAppHarness] = []

    override func setUp() async throws {
        access = BookmarkingFolderAccess()
        first = try HeadlessAppHarness(panels: access)
        launches = []
    }

    override func tearDown() async throws {
        for app in launches { app.destroy() }
        first?.destroy()
        first = nil
    }

    /// Quits and opens the app again over the same folders and preferences.
    private func relaunch() throws -> HeadlessAppHarness {
        let app = try HeadlessAppHarness(panels: access, relaunching: first)
        launches.append(app)
        return app
    }

    /// A new app and new folders, so one case leaves nothing for the next.
    private func startOver() throws {
        for app in launches { app.destroy() }
        launches = []
        first.destroy()
        access.nextChosenFolder = nil
        access.nextChosenFolders = []
        first = try HeadlessAppHarness(panels: access)
    }

    // MARK: - Doing things to folders

    /// Renames, deletes or throws away `folder`; where it is now, or nil when it is gone.
    @discardableResult
    private func apply(_ fate: Fate, to folder: URL) throws -> URL? {
        let files = FileManager.default
        switch fate {
        case .renamed:
            let renamed = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + " renamed")
            try files.moveItem(at: folder, to: renamed)
            return renamed
        case .deleted:
            try files.removeItem(at: folder)
            return nil
        case .trashed:
            // A folder standing in for the Trash; nothing is really thrown away.
            let trash = first.root.appendingPathComponent(".Trash", isDirectory: true)
            try files.createDirectory(at: trash, withIntermediateDirectories: true)
            let thrown = trash.appendingPathComponent(folder.lastPathComponent)
            try files.moveItem(at: folder, to: thrown)
            return thrown
        }
    }

    // MARK: - What gets saved

    private func savedPaths(_ app: HeadlessAppHarness) -> [String] {
        let preferences = app.appState.preferencesStore
        var paths = preferences.bookmarkKeys(withPrefix: "").compactMap { preferences.bookmark(for: $0)?.path }
        paths += preferences.manualSourceItemPaths
        paths += [
            preferences.lastManualSourcePath, preferences.lastManualDestinationPath,
            preferences.lastDeduplicateDestinationPath,
        ]
        paths += app.appState.watchedSourcesStore.states.map(\.source.path)
        return paths.filter { !$0.isEmpty }
    }

    private func assertNoTrashPathIsSaved(_ app: HeadlessAppHarness, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(savedPaths(app).filter(SavedFolderCondition.isInTrash), [], "saved", file: file, line: line)
    }

    /// A folder that was only renamed or moved is followed: its new path is saved, and the app
    /// says so once (chronoframe-planning#170). The launch after that has nothing to say.
    private func assertAMoveIsFollowedAndSaidOnce(
        _ app: HeadlessAppHarness, to moved: URL, watching: Bool = false,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        XCTAssertTrue(
            savedPaths(app).contains(where: { SavedFolderEntryPointTests.same($0, moved.path) }),
            "the new path is saved: \(savedPaths(app))",
            file: file, line: line
        )
        // A move found after launch is said on the next turn of the main actor.
        for _ in 0..<200 where app.appState.transientErrorMessage == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        let message = app.appState.transientErrorMessage ?? ""
        XCTAssertEqual(
            message.components(separatedBy: moved.lastPathComponent).count - 1, 1, "said: \(message)",
            file: file, line: line
        )

        if watching { app.appState.stopWatchingSources() }
        let next = try relaunch()
        if watching { await next.appState.startWatchingSources() }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(next.appState.transientErrorMessage, "said again", file: file, line: line)
        if watching { next.appState.stopWatchingSources() }
    }

    /// Saving a folder where it has moved to is fine, as long as the app says so.
    private func assertAMoveIsNotSavedSilently(
        _ app: HeadlessAppHarness, to moved: URL, file: StaticString = #filePath, line: UInt = #line
    ) {
        guard savedPaths(app).contains(where: { SavedFolderEntryPointTests.same($0, moved.path) }) else { return }
        let message = app.appState.transientErrorMessage ?? ""
        XCTAssertTrue(
            message.contains(moved.lastPathComponent),
            "saved \(moved.lastPathComponent) and said \(message.isEmpty ? "nothing" : message)",
            file: file, line: line
        )
    }

    private nonisolated static func same(_ lhs: String, _ rhs: String) -> Bool {
        URL(fileURLWithPath: lhs).standardizedFileURL.path == URL(fileURLWithPath: rhs).standardizedFileURL.path
    }

    // MARK: - Organize source and destination

    private func organizeSetUp() async throws -> (source: URL, library: URL) {
        let source = try first.folder("Pictures")
        try first.photo("IMG_20240102_101010.jpg", in: source, seed: 1)
        try await first.chooseSources([source])
        try await first.chooseDestination(first.library)
        return (source, first.library)
    }

    func testOrganizeSourceAtLaunch() async throws {
        for fate in Fate.allCases {
            try startOver()
            let (source, _) = try await organizeSetUp()
            let now = try apply(fate, to: source)
            let app = try relaunch()
            let setup = app.appState.setupStore
            assertNoTrashPathIsSaved(app)
            switch fate {
            case .renamed:
                XCTAssertTrue(Self.same(setup.sourcePath, now!.path), "followed: \(setup.sourcePath)")
                XCTAssertTrue(setup.unreachableSources.isEmpty)
                try await assertAMoveIsFollowedAndSaidOnce(app, to: now!)
            case .deleted, .trashed:
                XCTAssertEqual(setup.unreachableSources.map { Self.same($0.path, source.path) }, [true], "\(fate)")
                XCTAssertEqual(setup.unreachableSources.first?.isInTrash, fate == .trashed)
                XCTAssertTrue(Self.same(app.appState.preferencesStore.lastManualSourcePath, source.path), "still listed")
                XCTAssertNotNil(app.appState.unreachableSourceMessage, "\(fate)")
                await app.appState.startPreview(fromSetup: true)
                XCTAssertEqual(app.runStore.status, .idle, "no preview without the chosen folder: \(fate)")
            }
        }
    }

    /// The folder is found again without a relaunch when the app comes back from Finder.
    func testOrganizeSourceMovedWhileTheAppIsOpen() async throws {
        let (source, _) = try await organizeSetUp()
        let now = try XCTUnwrap(try apply(.renamed, to: source))
        await first.appState.recheckSourceReachability()
        XCTAssertTrue(Self.same(first.appState.setupStore.sourcePath, now.path))
        try await assertAMoveIsFollowedAndSaidOnce(first, to: now)
    }

    /// Opening the destination during a session can refresh its bookmark first.
    func testOrganizeDestinationWhoseBookmarkWasAlreadyRefreshed() async throws {
        let (_, library) = try await organizeSetUp()
        let now = try XCTUnwrap(try apply(.renamed, to: library))
        let preferences = first.appState.preferencesStore
        let saved = try XCTUnwrap(preferences.bookmark(for: "manual.destination"))
        preferences.storeBookmark(FolderBookmark(key: saved.key, path: now.path, data: saved.data))
        let app = try relaunch()
        XCTAssertTrue(Self.same(app.appState.setupStore.destinationPath, now.path))
        try await assertAMoveIsFollowedAndSaidOnce(app, to: now)
    }

    func testOrganizeSourceMovedIntoTheDestinationIsListedWithTheReason() async throws {
        let (source, library) = try await organizeSetUp()
        try FileManager.default.moveItem(at: source, to: library.appendingPathComponent("Pictures"))
        let app = try relaunch()
        XCTAssertEqual(app.appState.setupStore.unreachableSources.map(\.overlapsDestination), [true])
        XCTAssertNotNil(app.appState.unreachableSourceMessage)
        XCTAssertFalse(app.appState.canStartSetupRun)
    }

    func testOrganizeSourceOnADisconnectedDriveIsKept() async throws {
        let (source, _) = try await organizeSetUp()
        let absent = "/Volumes/Chronoframe-absent-\(UUID().uuidString)/Pictures"
        try FileManager.default.removeItem(at: source)
        let preferences = first.appState.preferencesStore
        let saved = try XCTUnwrap(preferences.bookmark(for: "manual.source"))
        preferences.storeBookmark(FolderBookmark(key: saved.key, path: absent, data: saved.data))
        preferences.lastManualSourcePath = absent
        preferences.manualSourceItemPaths = [absent]

        let app = try relaunch()

        XCTAssertEqual(app.appState.setupStore.unreachableSources.map(\.path), [absent])
        XCTAssertEqual(preferences.bookmark(for: "manual.source")?.path, absent, "the drive may come back")
        XCTAssertFalse(app.appState.canStartSetupRun)
    }

    func testOrganizeDestinationAtLaunch() async throws {
        for fate in Fate.allCases {
            try startOver()
            let library = try first.folder("Library \(fate)")
            let source = try first.folder("Source \(fate)")
            try first.photo("IMG_20240102_101010.jpg", in: source, seed: 1)
            try await first.chooseSources([source])
            try await first.chooseDestination(library)
            let now = try apply(fate, to: library)
            let app = try relaunch()
            let destination = app.appState.setupStore.destinationPath
            assertNoTrashPathIsSaved(app)
            switch fate {
            case .renamed:
                XCTAssertTrue(Self.same(destination, now!.path), "followed: \(destination)")
                try await assertAMoveIsFollowedAndSaidOnce(app, to: now!)
            case .trashed:
                XCTAssertEqual(destination, "", "a thrown-away destination is not chosen")
                XCTAssertTrue(
                    app.appState.transientErrorMessage?.contains(library.lastPathComponent) == true,
                    "\(app.appState.transientErrorMessage ?? "no message")"
                )
            case .deleted:
                // Still shown, so the person sees what is gone; nothing may quietly make a new,
                // empty library in its place. History reads the destination at launch.
                XCTAssertTrue(Self.same(destination, library.path), destination)
                await app.appState.historyStore.loadEntries()
                XCTAssertFalse(
                    FileManager.default.fileExists(atPath: library.path),
                    "made again; message \(app.appState.transientErrorMessage ?? "none")"
                )
            }
        }
    }

    // MARK: - Deduplicate folder and recent folders

    /// A Deduplicate folder of its own with one duplicate, cleaned up once, so it is a recent folder.
    private func deduplicateSetUp(_ name: String) async throws -> URL {
        let folder = try first.folder(name)
        try first.photo("a.jpg", in: folder, seed: 5)
        try first.photo("copy/a again.jpg", in: folder, seed: 5)
        access.nextChosenFolder = folder
        await first.appState.chooseDeduplicateDestinationFolder()
        first.appState.navigate(to: .deduplicate)
        try await first.scanForDuplicates()
        try await first.acceptSuggestionsAndCleanUp()
        XCTAssertEqual(first.dedupe.status, .completed)
        first.appState.resetDeduplicate()
        return folder
    }

    func testDeduplicateFolderAtLaunch() async throws {
        for fate in Fate.allCases {
            try startOver()
            let folder = try await deduplicateSetUp("Dedupe \(fate)")
            let now = try apply(fate, to: folder)
            let app = try relaunch()
            let shown = app.appState.deduplicateDestinationPath
            assertNoTrashPathIsSaved(app)
            XCTAssertFalse(SavedFolderCondition.isInTrash(shown), shown)
            switch fate {
            case .renamed:
                XCTAssertTrue(Self.same(shown, now!.path), "followed: \(shown)")
                try await assertAMoveIsFollowedAndSaidOnce(app, to: now!)
            case .trashed:
                XCTAssertFalse(app.appState.hasDedicatedDeduplicateDestinationPath)
                XCTAssertTrue(
                    app.appState.transientErrorMessage?.contains(folder.lastPathComponent) == true,
                    "\(app.appState.transientErrorMessage ?? "no message")"
                )
            case .deleted:
                XCTAssertFalse(app.appState.hasDedicatedDeduplicateDestinationPath, shown)
            }
        }
    }

    func testDeduplicateRecentFolderUse() async throws {
        for fate in Fate.allCases {
            try startOver()
            let folder = try await deduplicateSetUp("Recent \(fate)")
            let other = try first.folder("Other \(fate)")
            access.nextChosenFolder = other
            await first.appState.chooseDeduplicateDestinationFolder()
            let record = try XCTUnwrap(first.dedupe.runHistory.first { Self.same($0.folderPath, folder.path) })
            let now = try apply(fate, to: folder)
            access.nextChosenFolder = nil
            first.appState.dismissTransientError()

            first.appState.useDeduplicateHistoryFolder(record)

            let shown = first.appState.deduplicateDestinationPath
            let message = first.appState.transientErrorMessage ?? ""
            assertNoTrashPathIsSaved(first)
            switch fate {
            case .renamed:
                XCTAssertTrue(Self.same(shown, now!.path), shown)
                assertAMoveIsNotSavedSilently(first, to: now!)
            case .deleted, .trashed:
                XCTAssertTrue(Self.same(shown, other.path), "kept what was chosen: \(shown)")
                XCTAssertFalse(message.isEmpty, "\(fate)")
            }
        }
    }

    // MARK: - Protected folders

    /// A protected folder that is no longer where it was must stop every removal (INV-35).
    func testAProtectedFolderThatIsNotThereStopsRemoval() async throws {
        enum Change: CaseIterable { case renamed, deleted, trashed }
        for change in Change.allCases {
            try startOver()
            let library = try first.folder("Protected \(change)")
            try first.photo("a.jpg", in: library, seed: 5)
            let kept = try first.folder("Protected \(change)/Keep")
            try first.photo("a again.jpg", in: kept, seed: 5)
            access.nextChosenFolder = library
            await first.appState.chooseDeduplicateDestinationFolder()
            first.appState.addProtectedFolder(kept)
            XCTAssertNil(first.appState.transientErrorMessage)
            switch change {
            case .renamed: try apply(.renamed, to: kept)
            case .deleted: try apply(.deleted, to: kept)
            case .trashed: try apply(.trashed, to: kept)
            }
            let before = HeadlessFolderSnapshot(of: library)

            first.appState.navigate(to: .deduplicate)
            try await first.scanForDuplicates()

            XCTAssertNotNil(first.dedupe.protectionBlock, "\(change): the person is told")
            for cluster in first.dedupe.clusters {
                first.dedupe.acceptSuggestionsForCluster(cluster)
            }
            _ = first.dedupe.prepareReviewedCommitPlan()
            first.appState.commitDeduplicateDecisions()
            XCTAssertNotEqual(first.dedupe.status, .committing, "\(change)")
            XCTAssertEqual(HeadlessFolderSnapshot(of: library), before, "\(change): nothing was removed")
            first.appState.resetDeduplicate()
        }
    }

    /// A link left where the protected folder was: Chronoframe never follows links to decide what
    /// to protect (INV-15), so the folder that was protected can no longer be checked (INV-35).
    func testAProtectedFolderReplacedByALinkStopsRemoval() async throws {
        let library = try first.folder("Library of pictures")
        try first.photo("a.jpg", in: library, seed: 5)
        let kept = try first.folder("Library of pictures/zz Keep")
        try first.photo("a again.jpg", in: kept, seed: 5)
        access.nextChosenFolder = library
        await first.appState.chooseDeduplicateDestinationFolder()
        first.appState.addProtectedFolder(kept)
        XCTAssertNil(first.appState.transientErrorMessage)
        let moved = try XCTUnwrap(try apply(.renamed, to: kept))
        try FileManager.default.createSymbolicLink(at: kept, withDestinationURL: moved)

        first.appState.navigate(to: .deduplicate)
        try await first.scanForDuplicates()
        let block = first.dedupe.protectionBlock
        try await first.acceptSuggestionsAndCleanUpIfAllowed()

        XCTAssertNotNil(block, "the person is told")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: moved.appendingPathComponent("a again.jpg").path),
            "the protected photo was removed"
        )
    }

    // MARK: - Verify

    func testVerifyFolder() async throws {
        for fate in Fate.allCases {
            try startOver()
            let folder = try first.folder("Verify \(fate)")
            try first.photo("a.jpg", in: folder, seed: 3)
            access.nextChosenFolder = folder
            await first.appState.chooseVerifyFolder()
            await first.appState.runVerify()
            await first.appState.startVerifyTracking()
            let now = try apply(fate, to: folder)

            let app = try relaunch()
            await app.appState.runVerify()

            assertNoTrashPathIsSaved(app)
            switch fate {
            case .renamed:
                XCTAssertTrue(Self.same(app.appState.verifyLibraryPath, folder.path) || Self.same(app.appState.verifyLibraryPath, now!.path))
                XCTAssertEqual(app.appState.verifyStore.outcome?.summary.unchanged, 1, "its record follows it")
                try await assertAMoveIsFollowedAndSaidOnce(app, to: now!)
            case .deleted, .trashed:
                XCTAssertTrue(Self.same(app.appState.verifyLibraryPath, folder.path), app.appState.verifyLibraryPath)
                XCTAssertNil(app.appState.verifyStore.outcome, "nothing was checked, so nothing is reported missing")
                XCTAssertNotNil(app.appState.verifyStore.statusMessage, "\(fate)")
            }
        }
    }

    // MARK: - Watched folders

    func testWatchedFolderAtLaunch() async throws {
        for fate in Fate.allCases {
            try startOver()
            let folder = try first.folder("Watched \(fate)")
            try first.photo("a.jpg", in: folder, seed: 3)
            try await first.chooseDestination(first.library)
            await first.appState.startWatchingSources()
            access.nextChosenFolder = folder
            await first.appState.addWatchedSourceFolder()
            let id = try XCTUnwrap(
                first.appState.watchedSourcesStore.states.first { Self.same($0.source.path, folder.path) }?.id
            )
            first.appState.stopWatchingSources()
            let now = try apply(fate, to: folder)

            let app = try relaunch()
            await app.appState.startWatchingSources()
            defer { app.appState.stopWatchingSources() }
            let state = try XCTUnwrap(app.appState.watchedSourcesStore.state(for: id))

            switch fate {
            case .renamed:
                XCTAssertEqual(state.availability, .available)
                XCTAssertTrue(Self.same(state.source.path, now!.path), "followed: \(state.source.path)")
                try await assertAMoveIsFollowedAndSaidOnce(app, to: now!, watching: true)
            case .deleted:
                XCTAssertNotEqual(state.availability, .available)
                XCTAssertTrue(Self.same(state.source.path, folder.path), state.source.path)
            case .trashed:
                XCTExpectFailure("A watched folder moved to the Trash stays watched and its Trash path is saved (chronoframe-planning#77)") {
                    XCTAssertNotEqual(state.availability, .available)
                    assertNoTrashPathIsSaved(app)
                }
            }
            app.appState.removeWatchedSource(id: id)
        }
    }

    // MARK: - The camera clock's source access

    func testTheClockSheetIsUnavailableWhenTheSourceHasGone() async throws {
        let (source, _) = try await organizeSetUp()
        try await first.preview()
        let present = await first.appState.batchClockSourceAccess()
        XCTAssertFalse(present.isUnavailable)
        for fate in Fate.allCases {
            let now = try apply(fate, to: source)
            let access = await first.appState.batchClockSourceAccess()
            XCTAssertTrue(access.isUnavailable, "\(fate): pairs can't be read from a folder that isn't there")
            if let now {
                try FileManager.default.moveItem(at: now, to: source)
            } else {
                try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            }
        }
    }

    // MARK: - Undo from History

    /// Organizes into a library, then does something to it while the app is open.
    private func copiedLibrary(_ name: String) async throws -> (library: URL, receipt: RunHistoryEntry) {
        let library = try first.folder(name)
        let source = try first.folder("\(name) source")
        try first.photo("IMG_20240102_101010.jpg", in: source, seed: 1)
        try await first.chooseSources([source])
        try await first.chooseDestination(library)
        try await first.preview()
        try await first.copy()
        XCTAssertEqual(first.runStore.status, .finished, first.runStore.lastErrorMessage ?? "")
        return (library, try await first.historyEntry(.auditReceipt))
    }

    private func assertNothingWasUndone(
        _ app: HeadlessAppHarness, at now: URL?, unchanged before: HeadlessFolderSnapshot?, saved library: URL,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertNotEqual(app.runModel.heroState.tone, .success, app.runModel.heroState.title, file: file, line: line)
        XCTAssertNotEqual(app.runModel.heroState.title, "Undo complete", file: file, line: line)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: library.path), "the old folder was made again", file: file, line: line
        )
        if let now, let before {
            XCTAssertEqual(HeadlessFolderSnapshot(of: now), before, "the copies are kept", file: file, line: line)
        }
    }

    func testUndoingACopyWhoseLibraryHasGone() async throws {
        for fate in Fate.allCases {
            try startOver()
            let (library, receipt) = try await copiedLibrary("Copy \(fate)")
            let now = try apply(fate, to: library)
            let before = now.map(HeadlessFolderSnapshot.init(of:))

            try await first.undoFromHistory(receipt)

            XCTAssertEqual(first.runModel.heroState.title, "Undo not finished", "\(fate)")
            assertNothingWasUndone(first, at: now, unchanged: before, saved: library)
            assertNoTrashPathIsSaved(first)
        }
    }

    /// The app follows the renamed library at the next launch; its receipt still names the old
    /// folder, so Undo removes nothing and must say that (chronoframe-planning#94).
    func testUndoingACopyAfterTheLibraryWasRenamedAndTheAppReopened() async throws {
        let (library, _) = try await copiedLibrary("Renamed library")
        let now = try XCTUnwrap(try apply(.renamed, to: library))
        let before = HeadlessFolderSnapshot(of: now)
        let app = try relaunch()
        let receipt = try await app.historyEntry(.auditReceipt)

        try await app.undoFromHistory(receipt)

        XCTAssertEqual(app.runModel.heroState.title, "Nothing was removed")
        assertNothingWasUndone(app, at: now, unchanged: before, saved: library)
    }

    func testUndoingALayoutChangeWhoseLibraryHasGone() async throws {
        for fate in Fate.allCases {
            try startOver()
            let (library, _) = try await copiedLibrary("Layout \(fate)")
            try await first.reorganize(to: .yyyyMMDD)
            XCTAssertEqual(first.runStore.status, .reorganized, first.runStore.lastErrorMessage ?? "")
            let receipt = try await first.historyEntry(.reorganizeAuditReceipt)
            let now = try apply(fate, to: library)
            let before = now.map(HeadlessFolderSnapshot.init(of:))

            try await first.undoFromHistory(receipt)

            XCTAssertEqual(first.runStore.status, .failed, "\(fate)")
            XCTAssertEqual(first.runModel.stopReason, .undoDestinationUnreachable, "\(fate)")
            assertNothingWasUndone(first, at: now, unchanged: before, saved: library)
            first.appState.preferencesStore.folderStructure = .yyyyMM
        }
    }

    func testRestoringDuplicatesWhoseLibraryHasGone() async throws {
        for fate in Fate.allCases {
            try startOver()
            let folder = try await deduplicateSetUp("Restore \(fate)")
            let receipt = try await dedupeReceipt(in: folder)
            let now = try apply(fate, to: folder)
            let before = now.map(HeadlessFolderSnapshot.init(of:))
            let trashed = HeadlessFolderSnapshot(of: first.trash)

            first.appState.revertHistoryEntry(receipt)
            try await first.wait("the restore") { self.first.dedupe.status == .reverted || self.first.dedupeFailed }

            guard case let .failed(message) = first.dedupe.status else {
                XCTFail("\(fate): \(first.dedupe.status)")
                continue
            }
            XCTAssertTrue(message.contains("nothing was restored"), message)
            XCTAssertEqual(HeadlessFolderSnapshot(of: first.trash), trashed, "nothing left the Trash")
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the old folder was made again")
            if let now, let before { XCTAssertEqual(HeadlessFolderSnapshot(of: now), before) }
            first.appState.resetDeduplicate()
        }
    }

    private func dedupeReceipt(in folder: URL) async throws -> RunHistoryEntry {
        await first.appState.openDeduplicateRunHistory()
        try await first.wait("the cleanup's receipt") {
            self.first.appState.historyStore.entries.contains { $0.kind == .dedupeAuditReceipt }
        }
        return try XCTUnwrap(first.appState.historyStore.entries.first { $0.kind == .dedupeAuditReceipt })
    }
}

private extension BatchClockSheetModel.SourceAccess {
    var isUnavailable: Bool {
        if case .unavailable = self { return true }
        return false
    }
}
