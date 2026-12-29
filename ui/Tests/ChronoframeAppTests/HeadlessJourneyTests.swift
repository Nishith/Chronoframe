import Foundation
import XCTest
#if canImport(ChronoframeAppCore)
@testable import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
@testable import ChronoframeCore
#endif
@testable import ChronoframeApp

/// Whole journeys through the app: the real engines, stores and screens, with rules about what the
/// person would see rather than golden paragraphs (chronoframe-planning#165, item 1).
@MainActor
final class HeadlessJourneyTests: XCTestCase {
    private var app: HeadlessAppHarness!

    override func setUp() async throws {
        app = try HeadlessAppHarness()
    }

    override func tearDown() async throws {
        app?.destroy()
        app = nil
    }

    func testOrganizeThenUndoLeavesTheLibraryAsItWas() async throws {
        // A folder name that reads like a stop reason must not change what is suggested.
        let source = try app.folder("Permission Denied Photos")
        try app.photo("IMG_20240102_101010.jpg", in: source, seed: 1)
        try app.photo("IMG_20240315_121212.jpg", in: source, seed: 2)
        try app.photo("IMG_20240316_090000.jpg", in: source, seed: 2)
        try app.photo("IMG_20240401_080000.jpg", in: source, seed: 3)
        try app.photo("2023/05/05/family.jpg", in: app.library, seed: 40)
        try app.photo("2024/04/01/2024-04-01_001.jpg", in: app.library, seed: 3)
        let sourceBefore = HeadlessFolderSnapshot(of: source)
        let libraryBefore = HeadlessFolderSnapshot(of: app.library)

        try await app.chooseSources([source])
        try await app.chooseDestination(app.library)
        try await app.preview()

        assertTilesAddUp(app.runModel)
        assertShowsTheChosenFolders(app.runModel, sources: [source])
        XCTAssertNil(app.appState.transientErrorMessage)
        XCTAssertNil(app.runModel.stopReason, "a folder name is not a stop reason")

        try await app.copy()

        XCTAssertEqual(app.runStore.status, .finished, app.runStore.lastErrorMessage ?? "")
        assertFinishedRun(app.runModel)
        assertTilesAddUp(app.runModel)
        assertShowsTheChosenFolders(app.runModel, sources: [source])
        XCTAssertEqual(app.runModel.outcomeMetrics.copiedCount, app.runModel.outcomeMetrics.plannedCount)
        let copied = HeadlessFolderSnapshot(of: app.library).files.count - libraryBefore.files.count
        XCTAssertEqual(copied, app.runModel.outcomeMetrics.copiedCount)
        let receipt = try await app.historyEntry(.auditReceipt)
        await assertEveryHistoryPointerHasSomethingBehindIt(app.runModel)

        let screen = app.screen(.organize)
        defer { screen.close() }
        let finished = await screen.settledTexts()
        XCTAssertTrue(finished.contains("Copy complete"), "\(finished)")
        XCTAssertTrue(finished.contains(source.path) && finished.contains(app.library.path), "\(finished)")
        assertNoStagingPathOrPlaceholder(finished)
        // A later problem reaches the screen without anything else changing.
        app.appState.runLogStore.append(issue: RunIssue(severity: .warning, message: "Headless probe"))
        let warned = await screen.texts { $0.contains("1 warning") }
        XCTAssertTrue(warned.contains("1 warning"), "the screen did not follow the run log: \(warned)")

        // Another Chronoframe (the CLI, say) is working in the library: the undo cannot start.
        try await app.waitUntilTheLibraryIsFree()
        let other = try DestinationOperationLock.acquire(
            destinationRoot: app.library, surface: "cli", operation: "organize"
        )
        app.appState.revertHistoryEntry(receipt)
        try await app.wait("the refused undo") { self.app.runStore.status == .failed }
        other.release()
        assertNoSuccessClaim(app.runModel.heroState)
        XCTExpectFailure("An undo refused at the lock loses the destination: To shows the placeholder (tracker issue pending)") {
            XCTAssertEqual(app.runModel.destinationSummaryValue, app.library.path, "To")
        }

        try await app.undoFromHistory(receipt)

        XCTAssertEqual(app.runStore.status, .reverted)
        XCTAssertEqual(app.runModel.outcomeMetrics.revertedCount, copied)
        assertFinishedRun(app.runModel)
        XCTAssertEqual(
            HeadlessFolderSnapshot(of: app.library).difference(to: libraryBefore), [],
            "copy then undo must leave the library as it was"
        )
        XCTAssertEqual(HeadlessFolderSnapshot(of: source), sourceBefore, "the source is only read")

        // Undoing it again removes nothing, and must not say it did.
        try await app.undoFromHistory(receipt)
        XCTAssertEqual(app.runModel.outcomeMetrics.revertedCount, 0)
        assertNoSuccessClaim(app.runModel.heroState)
        let undone = await screen.settledTexts()
        XCTAssertFalse(undone.contains("Undo complete"), "\(undone)")
    }

    func testSeveralFoldersWithAnEventName() async throws {
        let party = try app.folder("Birthday Party")
        let card = try app.folder("Card Two")
        try app.photo("IMG_20240102_101010.jpg", in: party, seed: 1)
        try app.photo("IMG_20240102_111111.jpg", in: party, seed: 2)
        try app.photo("Beach/IMG_20240315_121212.jpg", in: card, seed: 3)
        try app.photo("IMG_20240401_080000.jpg", in: card, seed: 4)
        app.appState.preferencesStore.folderStructure = .yyyyMonEvent
        app.appState.preferencesStore.smartEventSuggestionsEnabled = true

        try await app.chooseSources([party, card])
        try await app.chooseDestination(app.library)
        try await app.preview()

        assertTilesAddUp(app.runModel)
        assertShowsTheChosenFolders(app.runModel, sources: [party, card])
        let rows = app.appState.previewReviewStore.items
        XCTAssertEqual(rows.count, 4)
        let suggested = Set(rows.compactMap { $0.eventSuggestion?.suggestedName })
        XCTAssertEqual(suggested, ["Beach"], "a chosen folder is never offered as an event name")
        XCTExpectFailure("A chosen folder still becomes an event folder with several source folders (chronoframe-planning#139)") {
            XCTAssertEqual(eventFolders(rows).intersection(["Birthday Party", "Card Two"]), [])
        }
        XCTAssertEqual(try savedOverrides(), [], "a suggestion is not saved until it is accepted")

        // Name one photo's event in Review, as its Save button does.
        let row = try XCTUnwrap(rows.first { $0.sourcePath.hasSuffix("IMG_20240401_080000.jpg") })
        await app.appState.previewReviewStore.saveRowEdit(
            for: row,
            pickedDay: ReviewDateDay.utcMidnight(
                of: try XCTUnwrap(row.resolvedDate), source: row.dateSource,
                bucketTimeZoneOffsetSeconds: row.bucketTimeZoneOffsetSeconds
            ),
            eventName: "Reunion"
        )
        XCTAssertNil(app.appState.previewReviewStore.errorMessage)
        XCTAssertTrue(app.appState.previewReviewStore.isStale)

        let screen = app.screen(.organize)
        defer { screen.close() }
        let stale = await screen.settledTexts()
        XCTAssertTrue(asksForARebuild(stale), "\(stale)")
        assertNoStagingPathOrPlaceholder(stale)

        try await app.rebuildPreview()
        assertShowsTheChosenFolders(app.runModel, sources: [party, card])
        XCTAssertEqual(try savedOverrides().compactMap(\.eventName), ["Reunion"])
        let fresh = await screen.texts { !self.asksForARebuild($0) }
        XCTAssertFalse(asksForARebuild(fresh), "the screen did not follow the rebuilt preview: \(fresh)")

        try await app.copy()

        XCTAssertEqual(app.runStore.status, .finished, app.runStore.lastErrorMessage ?? "")
        assertFinishedRun(app.runModel)
        assertTilesAddUp(app.runModel)
        assertShowsTheChosenFolders(app.runModel, sources: [party, card])
        let copied = HeadlessFolderSnapshot(of: app.library).files
        XCTAssertEqual(copied.count, 4)
        XCTAssertEqual(copied.filter { $0.contains("/Reunion/") }.count, 1, "\(copied)")
        _ = try await app.historyEntry(.auditReceipt)
        await assertEveryHistoryPointerHasSomethingBehindIt(app.runModel)
        let finished = await screen.texts { $0.contains("Copy complete") }
        XCTAssertTrue(finished.contains("Copy complete"), "\(finished)")
        assertNoStagingPathOrPlaceholder(finished)
    }

    private func asksForARebuild(_ texts: [String]) -> Bool {
        texts.contains { $0.contains("Rebuild the preview") }
    }

    /// The folders between the month and the file, for every planned row.
    private func eventFolders(_ rows: [PreviewReviewItem]) -> Set<String> {
        let root = app.library.pathComponents.count
        return Set(rows.compactMap(\.plannedDestinationPath).flatMap { path -> [String] in
            // <library>/2024/Jan/<event>/<file>
            let below = URL(fileURLWithPath: path).resolvingSymlinksInPath().pathComponents.dropFirst(root)
            return Array(below.dropFirst(2).dropLast())
        })
    }

    private func savedOverrides() throws -> [ReviewOverride] {
        let database = try OrganizerDatabase(url: app.library.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }
        return try database.loadReviewOverrides()
    }

    func testPhotosImportThenWatchedFolderImport() async throws {
        try await app.chooseDestination(app.library)
        app.appState.preparePhotosWorkspace()
        for asset in app.appState.photosImportStore.assets {
            app.appState.photosImportStore.toggleSelection(asset.id)
        }
        await app.appState.reviewAndImportSelectedPhotos()
        try await app.finishPreview()

        assertTilesAddUp(app.runModel)
        assertImportShowsNoStagingPath(app.runModel)
        try await app.rebuildPreview()
        XCTAssertTrue(app.appState.hasActivePhotosImport, "Rebuild Preview keeps the pending import")

        try await app.copy()

        XCTAssertEqual(app.runStore.status, .finished, app.runStore.lastErrorMessage ?? "")
        assertFinishedRun(app.runModel)
        assertTilesAddUp(app.runModel)
        assertImportShowsNoStagingPath(app.runModel)
        XCTAssertEqual(app.runModel.outcomeMetrics.copiedCount, HeadlessPhotosLibrary.assetIDs.count)
        // The copy removes its staging when it can read the library's queue at once; History may
        // still be writing it then, and the next launch's check removes it, which this is.
        try await app.wait("the used import's staging to be removed") {
            self.app.appState.photosImportStore.refreshResumableImport(
                destination: self.app.appState.currentDestinationCapture()
            )
            return self.stagedPhotosFiles().isEmpty
        }
        XCTAssertNil(app.appState.photosImportStore.resumable, "a finished import is not offered again")
        _ = try await app.historyEntry(.auditReceipt)
        await assertEveryHistoryPointerHasSomethingBehindIt(app.runModel)
        XCTAssertEqual(
            app.appState.historyStore.transferredSources.filter { $0.isReusableFolder }.map(\.sourcePath), [],
            "History never offers a Photos import's staging folder as a source"
        )

        // Where the import ends: the Run screen. (The Photos screen itself is not hosted: its
        // thumbnails ask the real Photos library.)
        let ran = app.screen(.organize)
        let finishedImport = await ran.texts(saying: "Copy complete")
        XCTAssertTrue(says(finishedImport, "Copy complete"), "\(finishedImport)")
        XCTExpectFailure("A Photos import shows its internal staging folder as From (tracker issue pending)") {
            XCTAssertFalse(says(finishedImport, "photos_import_staging"), "\(finishedImport)")
        }
        app.appState.runLogStore.append(issue: RunIssue(severity: .warning, message: "Headless probe"))
        let warned = await ran.texts { $0.contains("1 warning") }
        XCTAssertTrue(warned.contains("1 warning"), "the screen did not follow the run log: \(warned)")
        ran.close()
        app.appState.runLogStore.clear()

        // A watched folder: it counts what arrives, and its import runs from the folder itself.
        let watched = try app.folder("Card Inbox")
        await app.appState.startWatchingSources()
        app.folderAccess.nextChosenFolder = watched
        await app.appState.addWatchedSourceFolder()
        XCTAssertNil(app.appState.transientErrorMessage)
        let source = try XCTUnwrap(app.appState.watchedSourcesStore.states.first)
        // Arrives whole, with a time old enough not to wait out the five-second settling window.
        let outside = try app.photo("IMG_20240602_090000.jpg", in: app.folder("Staging elsewhere"), seed: 7)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: outside.path
        )
        let arrived = watched.appendingPathComponent(outside.lastPathComponent)
        try FileManager.default.moveItem(at: outside, to: arrived)
        try await countNewItems(1)

        let sources = app.screen(.organize)
        defer { sources.close() }
        app.appState.organizeSubSelection = .sources
        let listed = await sources.settledTexts()
        app.appState.watchedSourcesStore.setStoreNotice("Headless probe notice")
        let noticed = await sources.texts { $0.contains("Headless probe notice") }
        XCTAssertTrue(noticed.contains("Headless probe notice"), "the screen did not follow the store: \(listed)")

        try await app.waitUntilTheLibraryIsFree()
        await app.appState.reviewAndImportWatchedSource(id: source.id)
        try await app.finishPreview()
        XCTAssertTrue(app.appState.hasActiveWatchedImport)
        XCTAssertEqual(app.runModel.sourceSummaryValue, watched.path, "From")
        XCTAssertEqual(app.runModel.destinationSummaryValue, app.library.path, "To")
        assertTilesAddUp(app.runModel)

        try await app.copy()

        XCTAssertEqual(app.runStore.status, .finished, app.runStore.lastErrorMessage ?? "")
        assertFinishedRun(app.runModel)
        XCTAssertEqual(app.runModel.sourceSummaryValue, watched.path, "From")
        XCTAssertEqual(app.runModel.outcomeMetrics.copiedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: arrived.path), "the source is only read")
        try await countNewItems(0)
        app.appState.organizeSubSelection = .run
        let finished = await sources.texts { $0.contains("Copy complete") }
        XCTAssertTrue(finished.contains(watched.path), "\(finished)")
        assertNoStagingPathOrPlaceholder(finished)
    }

    /// Refresh until the count says `expected`: a file event landing during a scan puts the
    /// next one off for half a minute, and Refresh is what a person does about that.
    private func countNewItems(_ expected: Int) async throws {
        let store = app.appState.watchedSourcesStore
        for _ in 0..<30 {
            app.appState.refreshWatchedSources()
            if await waitForCondition(timeoutNanoseconds: 1_000_000_000, { store.totalPendingEstimate == expected }) { return }
        }
        XCTFail("\(store.totalPendingEstimate) new items counted, expected \(expected)")
    }

    private func stagedPhotosFiles() -> [String] {
        (try? FileManager.default.subpathsOfDirectory(atPath: app.photosStagingParent.path)) ?? []
    }

    private func assertImportShowsNoStagingPath(
        _ model: RunWorkspaceModel, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(model.destinationSummaryValue, app.library.path, "To", file: file, line: line)
        XCTExpectFailure("A Photos import shows its internal staging folder as From (tracker issue pending)") {
            XCTAssertFalse(
                model.sourceSummaryValue.contains("photos_import_staging"), model.sourceSummaryValue,
                file: file, line: line
            )
        }
    }

    func testDeduplicateThenRestore() async throws {
        let first = try app.photo("2024/01/02/2024-01-02_001.jpg", in: app.library, seed: 1)
        try app.photo("Album/first again.jpg", in: app.library, seed: 1)
        try app.photo("2024/03/15/2024-03-15_001.jpg", in: app.library, seed: 2)
        try app.photo("Album/second again.jpg", in: app.library, seed: 2)
        try app.photo("2024/04/01/2024-04-01_001.jpg", in: app.library, seed: 3)
        let before = HeadlessFolderSnapshot(of: app.library)
        try await app.chooseDestination(app.library)
        app.appState.navigate(to: .deduplicate)

        try await app.scanForDuplicates()
        XCTAssertEqual(app.dedupe.status, .readyToReview)
        XCTAssertEqual(app.dedupe.clusters.count, 2)
        try await app.acceptSuggestionsAndCleanUp()

        XCTAssertEqual(app.dedupe.status, .completed)
        let removed = try XCTUnwrap(app.dedupe.commitSummary).deletedCount
        XCTAssertEqual(removed, 2)
        let trashed = HeadlessFolderSnapshot(of: app.trash)
        XCTAssertEqual(trashed.files.count, removed, "what was reported removed is in the Trash")
        XCTAssertEqual(
            (HeadlessFolderSnapshot(of: app.library).contents + trashed.contents).sorted { $0.lexicographicallyPrecedes($1) },
            before.contents, "every file is in the library or the Trash"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path), "the dated copy is the one kept")
        let receipt = try await app.historyEntry(.dedupeAuditReceipt)

        let screen = app.screen(.deduplicate)
        defer { screen.close() }
        let done = await screen.settledTexts()
        XCTAssertTrue(says(done, "Deduplicate complete") && done.contains("Open History"), "\(done)")

        // A file changed in the Trash is refused, and the result stays on screen saying so.
        let altered = app.trash.appendingPathComponent(try XCTUnwrap(trashed.files.first))
        let original = try Data(contentsOf: altered)
        try headlessJPEG(seed: 99).write(to: altered)
        try await restore(receipt)
        let partly = DeduplicateView.revertedHeadline(for: app.dedupe.commitSummary)
        XCTAssertFalse(partly.isSuccess, partly.title)
        let needsAttention = await screen.texts(saying: partly.title)
        XCTAssertTrue(says(needsAttention, partly.title), "\(needsAttention)")
        XCTAssertTrue(says(needsAttention, "could not be restored"), "\(needsAttention)")

        // Put the file back as it was: History still offers the rest.
        try original.write(to: altered)
        try await restore(receipt)
        XCTAssertTrue(DeduplicateView.revertedHeadline(for: app.dedupe.commitSummary).isSuccess)
        XCTAssertEqual(HeadlessFolderSnapshot(of: app.library), before, "restore puts the library back")

        // Restoring again moves nothing, and must not say it did.
        try await restore(receipt)
        let again = DeduplicateView.revertedHeadline(for: app.dedupe.commitSummary)
        XCTAssertEqual(app.dedupe.commitSummary?.deletedCount, 0)
        XCTAssertFalse(again.isSuccess, again.title)
        let nothing = await screen.texts(saying: again.title)
        XCTAssertTrue(says(nothing, again.title), "\(nothing)")
        XCTAssertFalse(says(nothing, "Files restored from Trash"), "\(nothing)")

        // Done: the screen follows the store back to the start.
        app.appState.resetDeduplicate()
        let idle = await screen.texts { !self.says($0, again.title) }
        XCTAssertFalse(says(idle, again.title), "the screen did not follow the reset: \(idle)")
        XCTAssertNotEqual(idle, nothing)
    }

    private func says(_ texts: [String], _ phrase: String) -> Bool {
        texts.contains { $0.contains(phrase) }
    }

    private func restore(_ receipt: RunHistoryEntry) async throws {
        app.appState.resetDeduplicate()
        try await app.waitUntilTheLibraryIsFree()
        app.appState.revertHistoryEntry(receipt)
        try await app.wait("the restore") { self.app.dedupe.status == .reverted || self.app.dedupeFailed }
        XCTAssertEqual(app.dedupe.status, .reverted)
    }

    func testVerifyThenStartTracking() async throws {
        try app.photo("2024/01/02/2024-01-02_001.jpg", in: app.library, seed: 1)
        let damaged = try app.photo("2024/03/15/2024-03-15_001.jpg", in: app.library, seed: 2)
        let libraryBefore = HeadlessFolderSnapshot(of: app.library)
        app.folderAccess.nextChosenFolder = app.library
        await app.appState.chooseVerifyFolder()
        app.appState.selection = .verify
        let screen = app.screen(.verify)
        defer { screen.close() }
        let chosen = await screen.settledTexts()
        XCTAssertTrue(chosen.contains(app.library.path), "\(chosen)")

        // Each later state reaches the same hosted screen, so it follows the Verify store.
        await app.appState.runVerify()
        let untracked = await screen.texts(saying: "hasn't recorded this folder yet")
        XCTAssertTrue(says(untracked, "hasn't recorded this folder yet"), "\(untracked)")
        XCTAssertFalse(says(untracked, "matches its record"), "\(untracked)")
        await app.appState.startVerifyTracking()
        let tracking = await screen.texts(saying: "Tracking 2 files")
        XCTAssertTrue(says(tracking, "Tracking 2 files"), "\(tracking)")
        XCTAssertEqual(HeadlessFolderSnapshot(of: app.library), libraryBefore, "Verify only reads")

        try headlessJPEG(seed: 77).write(to: damaged)
        try app.photo("2024/04/01/2024-04-01_001.jpg", in: app.library, seed: 3)
        let finding = "2024/03/15/2024-03-15_001.jpg"
        await app.appState.runVerify()
        let found = await screen.texts(saying: finding)
        XCTAssertTrue(found.contains(finding), "\(found)")

        // Recording the new file must not clear the changed one from the screen (#163).
        XCTAssertTrue(app.appState.verifyStore.canStartTracking)
        await app.appState.startVerifyTracking()
        let afterTracking = await screen.settledTexts()
        XCTAssertTrue(afterTracking.contains(finding), "the changed file left the screen: \(afterTracking)")
        XCTAssertFalse(says(afterTracking, "matches its record"), "\(afterTracking)")

        await app.appState.runVerify()
        let again = await screen.settledTexts()
        XCTAssertTrue(again.contains(finding), "the changed file must stay until it is resolved: \(again)")

        app.appState.verifyStore.selectedPaths = [finding]
        await app.appState.markVerifyExpected()
        let resolved = await screen.texts(saying: "matches its record")
        XCTAssertTrue(says(resolved, "matches its record"), "\(resolved)")
        XCTAssertFalse(resolved.contains(finding), "\(resolved)")
    }

    func testReorganizeThenUndo() async throws {
        let source = try app.folder("Camera Uploads")
        try app.photo("IMG_20240102_101010.jpg", in: source, seed: 1)
        try app.photo("IMG_20240103_101010.jpg", in: source, seed: 2)
        try app.photo("IMG_20240315_121212.jpg", in: source, seed: 3)
        try await app.chooseSources([source])
        try await app.chooseDestination(app.library)
        try await app.preview()
        try await app.copy()
        XCTAssertEqual(app.runStore.status, .finished, app.runStore.lastErrorMessage ?? "")
        let asCopied = HeadlessFolderSnapshot(of: app.library)

        try await app.reorganize(to: .yyyyMMDD)

        XCTAssertEqual(app.runStore.status, .reorganized)
        XCTAssertEqual(app.runModel.outcomeMetrics.movedCount, 3)
        assertFinishedRun(app.runModel)
        XCTAssertEqual(app.runModel.destinationSummaryValue, app.library.path, "To")
        XCTAssertFalse(app.runModel.showsSourceLine, "a layout change has no From")
        XCTExpectFailure("A layout change shows the copy tiles: Found 0, To Copy 3 (tracker issue pending)") {
            if app.runModel.showsCopyTiles {
                assertTilesAddUp(app.runModel)
            }
        }
        let moved = HeadlessFolderSnapshot(of: app.library)
        XCTAssertNotEqual(moved.files, asCopied.files)
        XCTAssertEqual(moved.contents, asCopied.contents, "moving files changes no file")
        let receipt = try await app.historyEntry(.reorganizeAuditReceipt)

        let screen = app.screen(.organize)
        defer { screen.close() }
        let done = await screen.texts(saying: "Layout updated")
        XCTAssertTrue(done.contains("Layout updated"), "\(done)")
        assertNoStagingPathOrPlaceholder(done)
        app.appState.runLogStore.append(issue: RunIssue(severity: .warning, message: "Headless probe"))
        let warned = await screen.texts { $0.contains("1 warning") }
        XCTAssertTrue(warned.contains("1 warning"), "the screen did not follow the run log: \(warned)")

        try await app.undoFromHistory(receipt)

        XCTAssertEqual(app.runStore.status, .reorganized)
        XCTAssertEqual(app.runModel.outcomeMetrics.movedCount, 3)
        assertFinishedRun(app.runModel)
        let undone = HeadlessFolderSnapshot(of: app.library)
        XCTAssertEqual(undone.files, asCopied.files, "undoing a layout change puts every file back")
        XCTAssertEqual(undone.contents, asCopied.contents)
        XCTExpectFailure("Undoing a layout change leaves the empty day folders it made (tracker issue pending)") {
            XCTAssertEqual(undone.difference(to: asCopied), [])
        }
        XCTExpectFailure("An undone layout change reads as a new layout change: \"Layout updated\" (tracker issue pending)") {
            XCTAssertNotEqual(app.runModel.heroState.title, "Layout updated", app.runModel.heroState.message)
        }

        // Undoing it again moves nothing, and must not say it did.
        try await app.undoFromHistory(receipt)
        XCTAssertEqual(app.runModel.outcomeMetrics.movedCount, 0)
        XCTExpectFailure("Undoing a layout change twice moves nothing and still reports success (tracker issue pending)") {
            assertNoSuccessClaim(app.runModel.heroState)
        }
        let again = await screen.settledTexts()
        XCTAssertFalse(again.contains("Undo complete"), "\(again)")
    }

    /// A file that can't be read is left out of the copy, and the screen has to keep saying so.
    func testAnUnreadableFileIsReportedByTheCopy() async throws {
        let source = try app.folder("Camera Uploads")
        try app.photo("IMG_20240102_101010.jpg", in: source, seed: 1)
        let locked = try app.photo("IMG_20240103_101010.jpg", in: source, seed: 2)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }

        try await app.chooseSources([source])
        try await app.chooseDestination(app.library)
        try await app.preview()
        assertTilesAddUp(app.runModel)
        let screen = app.screen(.organize)
        defer { screen.close() }
        let previewed = await screen.texts(saying: "could not be read")
        XCTAssertTrue(says(previewed, "could not be read"), "\(previewed)")

        try await app.copy()

        XCTAssertEqual(app.runModel.outcomeMetrics.copiedCount, 1)
        XCTAssertGreaterThan(app.runModel.problemCount, 0, "the problem is still counted")
        assertNoSuccessClaim(app.runModel.heroState)
        assertTilesAddUp(app.runModel)
        let shown = await screen.texts(saying: app.runModel.heroState.title)
        XCTExpectFailure("A copy that leaves out an unreadable file says 0 failed and 0 were skipped (tracker issue pending)") {
            XCTAssertFalse(says(shown, "0 failed and 0 were skipped"), "\(shown)")
        }
        XCTExpectFailure("An unreadable file is counted as a problem but Problems lists nothing (tracker issue pending)") {
            XCTAssertTrue(
                app.runModel.issueEntries.contains { $0.text.contains(locked.lastPathComponent) },
                "\(app.runModel.issueEntries)"
            )
        }
    }

    /// The cause here is permissions; "Disk" is only the folder's name.
    func testAProblemsSuggestedFixIgnoresWordsInTheFolderName() async throws {
        let source = try app.folder("Old Disk Backup")
        try app.photo("IMG_20240102_101010.jpg", in: source, seed: 1)
        let year = app.library.appendingPathComponent("2024", isDirectory: true)
        try FileManager.default.createDirectory(at: year, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: year.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: year.path) }

        try await app.chooseSources([source])
        try await app.chooseDestination(app.library)
        try await app.preview()
        try await app.copy()

        XCTAssertEqual(app.runModel.outcomeMetrics.copiedCount, 0)
        assertNoSuccessClaim(app.runModel.heroState)
        let listed = app.runModel.issueEntries
        XCTAssertTrue(listed.contains { $0.text.contains("Old Disk Backup") }, "\(listed)")
        XCTExpectFailure("A problem's suggested fix is chosen by words in the file's path (tracker issue pending)") {
            let fixes = RunIssuesPanel.suggestedFixes(for: listed, stopReason: app.runModel.stopReason)
            XCTAssertFalse(fixes.contains { $0.hasPrefix("Free space") }, "\(fixes) for \(listed.map(\.text))")
        }
    }

    // MARK: - Rules

    /// The tiles count the same things, and together they are everything found.
    private func assertTilesAddUp(_ model: RunWorkspaceModel, file: StaticString = #filePath, line: UInt = #line) {
        let metrics = model.outcomeMetrics
        let accounting = RunAccounting.preview(metrics)
        XCTAssertGreaterThan(accounting.found, 0, file: file, line: line)
        XCTAssertTrue(
            accounting.isBalanced,
            "found \(accounting.found), new \(accounting.new), extra copies \(accounting.extraCopies), "
                + "already there \(accounting.alreadyThere), unreadable \(accounting.unreadable)",
            file: file, line: line
        )
        let tiles = Dictionary(uniqueKeysWithValues: model.metrics.map { ($0.id, Int($0.value.filter(\.isNumber)) ?? -1) })
        XCTAssertEqual(
            tiles["discovered"],
            (tiles["planned"] ?? 0) - model.context.metrics.plannedCompanionCount
                + (tiles["already"] ?? 0) + model.context.metrics.hashErrorCount,
            "tiles \(tiles)", file: file, line: line
        )
        XCTAssertLessThanOrEqual(tiles["duplicates"] ?? 0, tiles["planned"] ?? 0, file: file, line: line)
    }

    private func assertShowsTheChosenFolders(
        _ model: RunWorkspaceModel, sources: [URL], file: StaticString = #filePath, line: UInt = #line
    ) {
        // One folder is shown by its path; several by their names.
        let from = sources.count == 1 ? sources[0].path : sources.map(\.lastPathComponent).joined(separator: ", ")
        XCTAssertEqual(model.sourceSummaryValue, from, "From", file: file, line: line)
        XCTAssertEqual(model.destinationSummaryValue, app.library.path, "To", file: file, line: line)
    }

    private func assertNoStagingPathOrPlaceholder(
        _ texts: [String], file: StaticString = #filePath, line: UInt = #line
    ) {
        let offending = texts.filter {
            $0.contains("_staging") || $0.contains(".chronoframe_drop")
                || $0.contains("will appear here once you choose")
        }
        XCTAssertEqual(offending, [], file: file, line: line)
    }

    /// A run that ended well shows every stage done and a final rate.
    private func assertFinishedRun(_ model: RunWorkspaceModel, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            model.phaseEntries.allSatisfy { $0.state == .complete },
            "stages \(model.phaseEntries)", file: file, line: line
        )
        let rate = model.throughputSummaryValue
        XCTAssertNotNil(rate, "final rate", file: file, line: line)
        XCTAssertNotEqual(rate, "Starting…", file: file, line: line)
        XCTAssertNotEqual(rate, "Finishing…", file: file, line: line)
    }

    private func assertNoSuccessClaim(_ hero: RunHeroState, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotEqual(hero.tone, .success, "\(hero.title): \(hero.message)", file: file, line: line)
        XCTAssertFalse(hero.title.lowercased().contains("complete"), hero.title, file: file, line: line)
    }

    /// "The report and the receipt for undoing this copy are in History."
    private func assertEveryHistoryPointerHasSomethingBehindIt(
        _ model: RunWorkspaceModel, file: StaticString = #filePath, line: UInt = #line
    ) async {
        guard model.outcomeSummaryMessage.contains("History") else { return }
        let entries = app.appState.historyStore.entries
        XCTAssertTrue(entries.contains { $0.kind == .auditReceipt }, "\(entries)", file: file, line: line)
        if model.outcomeSummaryMessage.contains("report") {
            XCTAssertTrue(entries.contains { $0.kind == .dryRunReport || $0.kind == .csvArtifact }, "\(entries)", file: file, line: line)
        }
    }
}

private extension HeadlessFolderSnapshot {
    func difference(to other: HeadlessFolderSnapshot) -> [String] {
        Set(entries.keys).union(other.entries.keys).filter { entries[$0] != other.entries[$0] }.sorted()
    }
}
