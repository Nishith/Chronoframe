import Foundation
import XCTest
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
@testable import ChronoframeApp

/// chronoframe-planning#127: the folders a person chose are one saved list. A
/// single folder is a list of one, and nothing on it is left out of a run or
/// forgotten without the person removing it.
@MainActor
final class SavedSourceListTests: XCTestCase {
    private var harness: AppStateHarness!
    private var appState: AppState!
    private var root: URL!

    override func setUp() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("saved-sources-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = base.resolvingSymlinksInPath()
        harness = AppStateHarness()
        harness.preferencesStore.lastManualDestinationPath = try makeFolder("Library").path
        appState = harness.makeAppState()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        appState = nil
        harness = nil
    }

    // MARK: - One plain folder

    func testOnePlainFolderThatGoesAwayStaysListedWhenAnotherIsAdded() async throws {
        let card = try makeFolder("Card")
        await appState.addSourceItems([card])
        await relaunch()
        try FileManager.default.removeItem(at: card)
        await appState.recheckSourceReachability()

        await appState.addSourceItems([try makeFolder("Delta")])

        XCTAssertEqual(unreachableNames(), ["Card"])
        XCTAssertEqual(listedNames(), ["Delta"])
        XCTAssertFalse(appState.canStartRun)
    }

    func testOnePlainFolderThatGoesAwayBlocksThePreview() async throws {
        let card = try makeFolder("Card")
        await appState.addSourceItems([card])
        await relaunch()
        try FileManager.default.removeItem(at: card)

        await appState.startPreview()

        XCTAssertTrue(harness.engine.preflightConfigurations.isEmpty)
        XCTAssertEqual(unreachableNames(), ["Card"])
    }

    func testAPlainFolderRenamedWhileTheAppWasClosedIsKeptWhenAnotherIsAdded() async throws {
        let card = try makeFolder("Card")
        await appState.addSourceItems([card])
        let renamed = try move(card, to: "Card2")
        await relaunch { $0.resolvedBookmarks["manual.source"] = ResolvedFolderBookmark(url: renamed) }

        await appState.addSourceItems([try makeFolder("Delta")])

        XCTAssertEqual(listedNames(), ["Card2", "Delta"])
        XCTAssertTrue(unreachableNames().isEmpty)
    }

    func testAPlainFolderRenamedWhileTheAppIsOpenIsStillListedWhenItIsAwayLater() async throws {
        let card = try makeFolder("Card")
        await appState.addSourceItems([card])
        let renamed = try move(card, to: "Card2")
        harness.folderAccessService.resolvedBookmarks["manual.source"] = ResolvedFolderBookmark(url: renamed)
        await appState.recheckSourceReachability()

        try FileManager.default.removeItem(at: renamed)
        await relaunch { $0.bookmarkResolutionFailures = ["manual.source"] }

        XCTAssertEqual(unreachableNames(), ["Card2"])
        XCTAssertFalse(appState.canStartRun)
    }

    // MARK: - A bookmark that can't be written

    func testAFailedBookmarkWriteNeverBringsBackAnOlderFolder() async throws {
        await appState.selectSourceFolder(try makeFolder("Old"))
        harness.folderAccessService.bookmarkCreationFailures["manual.source"] = CocoaError(.fileWriteUnknown)
        await appState.selectSourceFolder(try makeFolder("New"))

        await relaunch()

        XCTAssertEqual(allNames(), ["New"])
    }

    func testAFailedBookmarkWriteAfterARemoveNeverBringsBackAnOlderFolder() async throws {
        let old = try makeFolder("Old")
        await appState.selectSourceFolder(old)
        await appState.addSourceItems([try makeFolder("Alpha"), try makeFolder("Beta")])
        await appState.removeSourceItem(old)
        harness.folderAccessService.bookmarkCreationFailures["manual.source"] = CocoaError(.fileWriteUnknown)
        harness.folderAccessService.bookmarkCreationFailures["manual.sourceItem.0"] = CocoaError(.fileWriteUnknown)
        await appState.removeSourceItem(harness.setupStore.sourceItems[1])

        await relaunch()

        XCTAssertEqual(allNames(), ["Alpha"])
    }

    func testAFolderFromHistoryWithoutABookmarkNeverBringsBackAnOlderFolder() async throws {
        await appState.selectSourceFolder(try makeFolder("Old"))
        await appState.useHistoricalSource(historyRecord(try makeFolder("New")))

        await relaunch()

        XCTAssertEqual(allNames(), ["New"])
    }

    func testAFailedBookmarkWriteNeverBringsBackAnOlderDestination() async throws {
        await appState.selectDestinationFolder(try makeFolder("Old Library"))
        harness.folderAccessService.bookmarkCreationFailures["manual.destination"] = CocoaError(.fileWriteUnknown)
        await appState.selectDestinationFolder(try makeFolder("New Library"))

        await relaunch()

        XCTAssertEqual(Self.name(harness.setupStore.destinationPath), "New Library")
    }

    // MARK: - A folder moved while the app is open

    func testRemovingAFolderMovedIntoTheDestinationStaysRemoved() async throws {
        let folders = try ["Alpha", "Beta", "Gamma"].map(makeFolder)
        await appState.addSourceItems(folders)
        let moved = try move(folders[2], to: "Library/Gamma")
        harness.folderAccessService.resolvedBookmarks["manual.sourceItem.2"] = ResolvedFolderBookmark(
            url: moved,
            refreshedBookmark: FolderBookmark(key: "manual.sourceItem.2", path: moved.path, data: Data([9]))
        )
        await appState.recheckSourceReachability()
        XCTAssertEqual(unreachableNames(), ["Gamma"], "Setup for the test")

        await appState.removeUnreachableSource(harness.setupStore.unreachableSources[0])
        await relaunch()

        XCTAssertEqual(allNames().sorted(), ["Alpha", "Beta"])
        XCTAssertEqual(harness.preferencesStore.manualSourceItemPaths.map(Self.name), ["Alpha", "Beta"])
    }

    // MARK: - A share that doesn't answer

    func testAShareThatNeverAnswersDoesNotFreezeRemove() async throws {
        let folders = try ["Alpha", "Beta"].map(makeFolder)
        await appState.addSourceItems(folders)
        appState.sourceProbeTimeout = .milliseconds(500)
        let gate = Gate()
        appState.sourcePresenceProbe = { path in
            guard path.hasSuffix("Beta") else { return FileManager.default.fileExists(atPath: path) }
            await gate.wait()
            return true
        }

        let remove = Task { await appState.removeSourceItem(folders[0]) }
        // Bounded waits: without the limit both would wait on the share for ever.
        let removed = await waitForCondition(timeoutNanoseconds: 10_000_000_000) { self.allNames() == ["Beta"] }
        XCTAssertTrue(removed)
        XCTAssertEqual(unreachableNames(), ["Beta"], "No answer is shown as can't be reached")
        let answered = expectation(description: "The preview was refused without the share answering")
        let preview = Task {
            await appState.startPreview()
            answered.fulfill()
        }
        await fulfillment(of: [answered], timeout: 10)
        XCTAssertTrue(harness.engine.preflightConfigurations.isEmpty)

        await gate.open()
        await remove.value
        await preview.value
    }

    // MARK: - What older builds left, and a list that can't be staged

    /// An older build could leave another folder's bookmark under `manual.source`.
    func testAnOlderFoldersBookmarkIsNotTakenForTheSavedFolder() async throws {
        let old = try makeFolder("Old")
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.source", path: old.path, data: Data(old.path.utf8))
        )
        harness.preferencesStore.lastManualSourcePath = try makeFolder("New").path

        await relaunch()

        XCTAssertEqual(listedNames(), ["New"])
        XCTAssertTrue(unreachableNames().isEmpty)
    }

    func testAListThatCannotBeStagedKeepsEveryFolderListedAndBlocked() async throws {
        await appState.addSourceItems(try ["Alpha", "Beta"].map(makeFolder))
        // The staging root would be inside a file, so it can't be created.
        let file = root.appendingPathComponent("file")
        try Data().write(to: file)
        harness = AppStateHarness(relaunching: harness)

        appState = harness.makeAppState(
            droppedItemStager: DroppedItemStager(stagingRoot: file.appendingPathComponent("drops"))
        )

        XCTAssertEqual(unreachableNames(), ["Alpha", "Beta"])
        XCTAssertTrue(listedNames().isEmpty)
        XCTAssertEqual(harness.preferencesStore.manualSourceItemPaths.map(Self.name), ["Alpha", "Beta"])
        XCTAssertFalse(appState.canStartRun)
        XCTAssertNotNil(appState.transientErrorMessage)
    }

    // MARK: - Inside a listed folder, but never read

    func testAddingAHiddenFolderInsideAListedOneDoesNotSayItIsCovered() async throws {
        try await assertAddedInsideAListedFolderStaysListedAsNotRead("Card/.hidden")
    }

    func testAddingAPhotoLibraryInsideAListedOneDoesNotSayItIsCovered() async throws {
        try await assertAddedInsideAListedFolderStaysListedAsNotRead("Card/Old.photoslibrary")
    }

    private func assertAddedInsideAListedFolderStaysListedAsNotRead(
        _ path: String, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        await appState.addSourceItems([try makeFolder("Card")])
        let inner = try makeFolder(path)

        await appState.addSourceItems([inner])

        XCTAssertNil(appState.transientErrorMessage, file: file, line: line)
        XCTAssertEqual(listedNames(), ["Card"], file: file, line: line)
        XCTAssertEqual(
            harness.setupStore.unreachableSources,
            [UnreachableSourceFolder(path: inner.path, unreadInside: "Card")],
            file: file, line: line
        )
        XCTAssertFalse(appState.canStartRun, file: file, line: line)
    }

    // MARK: - Fixtures

    private func relaunch(_ configure: (MockFolderAccessService) -> Void = { _ in }) async {
        harness = AppStateHarness(relaunching: harness)
        configure(harness.folderAccessService)
        appState = harness.makeAppState()
        // A several-folder list may be shown a turn later.
        _ = await waitForCondition(timeoutNanoseconds: 200_000_000) { !self.harness.setupStore.sourceItems.isEmpty }
    }

    private func makeFolder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    private func move(_ folder: URL, to name: String) throws -> URL {
        let target = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: target)
        return target.resolvingSymlinksInPath()
    }

    private static func name(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    private func listedNames() -> [String] {
        harness.setupStore.sourceItems.map(\.lastPathComponent)
    }

    private func unreachableNames() -> [String] {
        harness.setupStore.unreachableSources.map(\.name)
    }

    /// Everything Setup shows as a source, listed or blocking.
    private func allNames() -> [String] {
        let listed = harness.setupStore.sourceItems.isEmpty && !harness.setupStore.sourcePath.isEmpty
            ? [Self.name(harness.setupStore.sourcePath)]
            : listedNames()
        return listed + unreachableNames()
    }

    private func historyRecord(_ folder: URL) -> TransferredSourceRecord {
        TransferredSourceRecord(
            sourcePath: folder.path,
            firstTransferredAt: Date(),
            lastTransferredAt: Date(),
            runCount: 1,
            lastCopiedCount: 1,
            totalCopiedCount: 1
        )
    }
}

/// Holds callers until opened.
actor Gate {
    private var opened = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        opened = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

/// Holds every question about one folder until the test answers it.
actor SlowFolder {
    private let name: String
    private(set) var asked = 0
    private var held: [CheckedContinuation<Void, Never>] = []
    private var isAwake = false

    init(_ name: String) {
        self.name = name
    }

    func isPresent(_ path: String) async -> Bool {
        if URL(fileURLWithPath: path).lastPathComponent == name {
            asked += 1
            if !isAwake {
                await withCheckedContinuation { held.append($0) }
            }
        }
        return FileManager.default.fileExists(atPath: path)
    }

    /// Fails, rather than hanging, when the question never comes.
    func waitUntilAsked(times: Int, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 where asked < times {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        if asked < times {
            XCTFail("\(name) was asked about \(asked) times, not \(times)", file: file, line: line)
        }
    }

    /// Answers the questions held now; later ones are held again.
    func answer() {
        for question in held { question.resume() }
        held = []
    }

    /// Answers them, and every later one at once.
    func wake() {
        isAwake = true
        answer()
    }
}

/// The one gate before a preview or copy, and edits that were waiting on it
/// (chronoframe-planning#127).
@MainActor
final class SourceGateTests: XCTestCase {
    private var harness: AppStateHarness!
    private var root: URL!

    override func setUp() async throws {
        harness = AppStateHarness()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("source-gate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = base.resolvingSymlinksInPath()
        harness.preferencesStore.lastManualDestinationPath = try makeFolder("Library").path
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        harness = nil
    }

    func testCopyDoesNotSwitchToADestinationChosenDuringTheCheck() async throws {
        let appState = try await launch()
        try await preview(appState)
        let before = harness.engine.preflightConfigurations.count
        let probe = holdFirstProbe(of: appState)
        let copy = Task { await appState.startTransfer() }
        await probe.waitUntilAsked()

        await appState.selectDestinationFolder(try makeFolder("Other Library"))
        await probe.answer(absent: nil)
        await copy.value

        XCTAssertEqual(harness.engine.preflightConfigurations.count, before)
        XCTAssertEqual(
            appState.transientErrorMessage,
            "Your folders or settings changed while Chronoframe was checking them. Preview again before copying."
        )
    }

    func testAnAddStillWaitingWhenARunStartsIsNotApplied() async throws {
        let appState = try await launch()
        let probe = holdFirstProbe(of: appState)
        let add = Task { await appState.addSourceItems([self.root.appendingPathComponent("Delta")]) }
        _ = try makeFolder("Delta")
        await probe.waitUntilAsked()

        await startARun()
        await probe.answer(absent: nil)
        await add.value

        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Alpha", "Beta"])
        XCTAssertEqual(appState.transientErrorMessage, Self.overtakenByARun)
    }

    func testARemoveStillWaitingWhenARunStartsIsNotApplied() async throws {
        let appState = try await launch()
        let probe = holdFirstProbe(of: appState)
        let remove = Task { await appState.removeSourceItem(self.harness.setupStore.sourceItems[0]) }
        await probe.waitUntilAsked()
        await startARun()

        await probe.answer(absent: nil)
        await remove.value

        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Alpha", "Beta"])
        XCTAssertEqual(savedNames(), ["Alpha", "Beta"])
        XCTAssertEqual(appState.transientErrorMessage, Self.overtakenByARun)
    }

    private static let overtakenByARun = "That change wasn't made because a copy or preview is running."

    func testAFreeMonthCopyWaitsForTheFolders() async throws {
        let appState = try await launch(metered: true)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Beta"))
        let option = try XCTUnwrap(
            FreeMonthBatchPlanner.options(newFilesByMonth: ["2026-10": 10], remaining: 500).first
        )

        await appState.startFreeMonthCopy(option)

        XCTAssertTrue(harness.engine.preflightConfigurations.isEmpty)
        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Beta"])
    }

    func testAnOfferedFreeBatchWaitsForTheFolders() async throws {
        let appState = try await launch(metered: true)
        let transfer = PlannedTransfer(
            sourcePath: "/tmp/a.jpg", destinationPath: "/tmp/b.jpg",
            identity: FileIdentity(size: 1, digest: "a"), dateBucket: "2026-03", isDuplicate: false
        )
        harness.engine.startMode = .fails(TrialAuthorizationError(
            refusal: .allowanceSpent(TrialRefusal(meter: .organize, requested: 40, remaining: 1)),
            offeredBatch: FreeTestBatch(included: [transfer], deferredCount: 39)
        ))
        await appState.startTransfer()
        appState.confirmRunPrompt()
        let offered = await waitForCondition { self.harness.runSessionStore.lastOfferedBatch != nil }
        XCTAssertTrue(offered, "Setup for the test")
        let before = harness.engine.preflightConfigurations.count
        try FileManager.default.removeItem(at: root.appendingPathComponent("Beta"))

        await appState.runOfferedFreeTestBatch()

        XCTAssertEqual(harness.engine.preflightConfigurations.count, before)
        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Beta"])
    }

    func testThePreviewAfterAnUnlockWaitsForTheFolders() async throws {
        let appState = try await launch(metered: true)
        try await finishACopy(appState)
        let before = harness.engine.preflightConfigurations.count
        try FileManager.default.removeItem(at: root.appendingPathComponent("Beta"))

        appState.requestUnlockForPlan(requested: 6_000, fromFinishedRun: true)
        await appState.retryAfterUnlock()

        XCTAssertEqual(harness.engine.preflightConfigurations.count, before)
    }

    func testACleanupStartedWhileTheFoldersAreCheckedStopsThePreviewAfterAnUnlock() async throws {
        harness.deduplicateEngine.holdScanOpen = true
        let appState = try await launch(metered: true)
        try await finishACopy(appState)
        let before = harness.engine.preflightConfigurations.count
        let probe = holdFirstProbe(of: appState)
        appState.requestUnlockForPlan(requested: 6_000, fromFinishedRun: true)
        let retry = Task { await appState.retryAfterUnlock() }
        await probe.waitUntilAsked()

        appState.startDeduplicateScan()
        let working = await waitForCondition { self.harness.deduplicateSessionStore.isWorking }
        XCTAssertTrue(working)
        await probe.answer(absent: nil)
        await retry.value

        XCTAssertEqual(harness.engine.preflightConfigurations.count, before)
        XCTAssertEqual(appState.transientErrorMessage, "Finish the duplicate cleanup before organizing.")
        harness.deduplicateEngine.finishHeldScan()
    }

    /// Choosing a destination opens access to the saved folders again; a share
    /// that isn't there must not be mounted for that.
    func testChoosingADestinationNeverMountsTheSavedFolders() async throws {
        let appState = try await launch()
        let other = try makeFolder("Other Library")
        harness.folderAccessService.mountingRequests = []

        await appState.selectDestinationFolder(other)

        let requests = harness.folderAccessService.mountingRequests
        XCTAssertTrue(requests.contains { $0.key.hasPrefix("manual.sourceItem.") }, "Setup for the test")
        XCTAssertEqual(requests.filter { $0.mounting == .allowed }.map(\.key), [])
    }

    func testAPlainFolderWhoseBookmarkWasDroppedIsListedAgainOnceItIsBack() async throws {
        let card = root.appendingPathComponent("Card", isDirectory: true)
        harness.preferencesStore.lastManualSourcePath = card.path
        harness.preferencesStore.storeBookmark(FolderBookmark(key: "manual.source", path: card.path, data: Data([1])))
        harness.folderAccessService.bookmarkResolutionFailures = ["manual.source"]
        let appState = harness.makeAppState()
        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Card"], "Setup for the test")

        _ = try makeFolder("Card")
        await appState.recheckSourceReachability()

        XCTAssertTrue(harness.setupStore.unreachableSources.isEmpty)
        XCTAssertTrue(appState.canStartRun)
        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Card"])
    }

    /// A bookmark that fails for a folder that was there all along is not
    /// proof of anything: the folder stays listed as unreachable.
    func testAPresentFolderWhoseBookmarkFailsStaysBlocked() async throws {
        let card = try makeFolder("Card")
        harness.preferencesStore.lastManualSourcePath = card.path
        harness.preferencesStore.storeBookmark(FolderBookmark(key: "manual.source", path: card.path, data: Data([1])))
        harness.folderAccessService.bookmarkResolutionFailures = ["manual.source"]
        let appState = harness.makeAppState()

        await appState.recheckSourceReachability()
        await appState.recheckSourceReachability()

        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Card"])
        XCTAssertFalse(appState.canStartRun)
    }

    func testTheSourceStepSaysOverlapNotUnreachable() {
        harness.setupStore.setUnreachableSources([UnreachableSourceFolder(path: "/a/One", overlapsDestination: true)])
        let model = SetupScreenModel(
            setupStore: harness.setupStore, preferencesStore: harness.preferencesStore, isRunInProgress: false
        )

        XCTAssertEqual(model.sourceStepState, .needed("Overlaps the destination", .warning))
    }

    func testAFolderThatReturnsInsideAHiddenFolderStaysListedAndBlocks() async throws {
        harness.folderAccessService.bookmarkResolutionFailures = ["manual.sourceItem.2"]
        let appState = try await launch(extra: "Gamma")
        harness.folderAccessService.bookmarkResolutionFailures = []
        harness.folderAccessService.resolvedBookmarks["manual.sourceItem.2"] = ResolvedFolderBookmark(
            url: try makeFolder("Alpha/.cache/Gamma"), refreshedBookmark: nil
        )

        await appState.recheckSourceReachability()

        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Gamma"])
        XCTAssertFalse(appState.canStartRun)
    }

    /// An import keeps its own preview, so a check that was already under way
    /// must not rebuild Setup's list under it.
    func testAnImportStartedWhileTheFoldersAreCheckedKeepsItsPreview() async throws {
        let watched = try makeFolder("Watched")
        let source = WatchedSource(path: watched.path, label: "watched")
        let store = WatchedSourcesStore()
        store.insert(source)
        store.setAvailability(id: source.id, .available)
        harness.preferencesStore.storeBookmark(FolderBookmark(
            key: SourceWatchCoordinator.bookmarkKey(for: source.id), path: watched.path, data: Data(watched.path.utf8)
        ))
        let appState = try await launch(watchedSourcesStore: store)
        let probe = holdFirstProbe(of: appState)
        let check = Task { await appState.recheckSourceReachability() }
        await probe.waitUntilAsked()

        await appState.reviewAndImportWatchedSource(id: source.id)
        XCTAssertTrue(appState.hasActiveWatchedImport, "Setup for the test")
        try FileManager.default.removeItem(at: root.appendingPathComponent("Beta"))
        await probe.answer(absent: "Beta")
        await check.value

        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Alpha", "Beta"])
        XCTAssertTrue(harness.setupStore.unreachableSources.isEmpty)
    }

    func testACleanupStartedWhileTheFoldersAreCheckedStopsThePreview() async throws {
        harness.deduplicateEngine.holdScanOpen = true
        let appState = try await launch()
        let probe = holdFirstProbe(of: appState)
        let start = Task { await appState.startPreview() }
        await probe.waitUntilAsked()

        appState.startDeduplicateScan()
        let working = await waitForCondition { self.harness.deduplicateSessionStore.isWorking }
        XCTAssertTrue(working)
        await probe.answer(absent: nil)
        await start.value

        XCTAssertTrue(harness.engine.preflightConfigurations.isEmpty)
        XCTAssertEqual(appState.transientErrorMessage, "Finish the duplicate cleanup before organizing.")
        harness.deduplicateEngine.finishHeldScan()
    }

    /// The answer is about the folders that were asked about, and no others.
    func testALateAnswerLeavesAFolderChosenMeanwhileAlone() async throws {
        let appState = try await launch()
        let probe = holdFirstProbe(of: appState)
        let check = Task { await appState.recheckSourceReachability() }
        await probe.waitUntilAsked()

        await appState.selectSourceFolder(try makeFolder("Delta"))
        harness.folderAccessService.bookmarkResolutionFailures = ["manual.source"]
        await probe.answer(absent: nil)
        await check.value

        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Delta"])
        XCTAssertTrue(harness.setupStore.unreachableSources.isEmpty)
    }

    /// The disk can take seconds: the button shows it, and a second click from
    /// anywhere is answered.
    func testASecondClickWhileTheFoldersAreCheckedSaysSo() async throws {
        let appState = try await launch()
        let probe = holdFirstProbe(of: appState)
        let start = Task { await appState.startPreview() }
        await probe.waitUntilAsked()

        XCTAssertTrue(setupModel().context.isCheckingSourceFolders)
        await appState.startPreview()
        XCTAssertEqual(appState.transientErrorMessage, "Chronoframe is still checking your folders.")
        appState.transientErrorMessage = nil
        await appState.startTransfer()
        XCTAssertEqual(appState.transientErrorMessage, "Chronoframe is still checking your folders.")

        await probe.answer(absent: nil)
        await start.value
        XCTAssertFalse(setupModel().context.isCheckingSourceFolders)
        XCTAssertEqual(harness.engine.preflightConfigurations.count, 1)
    }

    /// A folder that would be skipped says so, in its own words.
    func testWordingForAFolderThatWouldBeSkipped() {
        let folders = [UnreachableSourceFolder(path: "/a/Alpha/.cache/Gamma", unreadInside: "Alpha")]

        XCTAssertEqual(UnreachableSourceText.rowStatus(folders[0]), "Not read inside “Alpha”")
        XCTAssertEqual(UnreachableSourceText.badge(folders), "Folder won't be read")
        XCTAssertEqual(UnreachableSourceText.summaryValue(folders), "Not read")
        XCTAssertEqual(UnreachableSourceText.nextStep(folders), "Remove “Gamma” or the folder that contains it")
        XCTAssertEqual(UnreachableSourceText.previewHint(folders), "Remove the folder that won't be read first")
        XCTAssertEqual(
            UnreachableSourceText.blockMessage(folders),
            "“Gamma” is hidden or inside a package, so reading “Alpha” skips it. Remove it from the list to see a preview."
        )
    }

    /// With the folder that skipped it gone, it is read on its own.
    func testRemovingTheFolderThatSkippedAnotherBringsThatOneIn() async throws {
        harness.folderAccessService.bookmarkResolutionFailures = ["manual.sourceItem.2"]
        let appState = try await launch(extra: "Gamma")
        harness.folderAccessService.bookmarkResolutionFailures = []
        harness.folderAccessService.resolvedBookmarks["manual.sourceItem.2"] = ResolvedFolderBookmark(
            url: try makeFolder("Alpha/.cache/Gamma"), refreshedBookmark: nil
        )
        await appState.recheckSourceReachability()

        await appState.removeSourceItem(harness.setupStore.sourceItems[0])

        XCTAssertTrue(harness.setupStore.unreachableSources.isEmpty)
        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Beta", "Gamma"])
        XCTAssertTrue(appState.canStartRun)
    }

    /// An import previewed during the wait must not be what gets copied.
    func testCopyDoesNotSwitchToAnImportPreviewedDuringTheCheck() async throws {
        let watched = try makeFolder("Watched")
        let source = WatchedSource(path: watched.path, label: "watched")
        let store = WatchedSourcesStore()
        store.insert(source)
        store.setAvailability(id: source.id, .available)
        harness.preferencesStore.storeBookmark(FolderBookmark(
            key: SourceWatchCoordinator.bookmarkKey(for: source.id), path: watched.path, data: Data(watched.path.utf8)
        ))
        let appState = try await launch(watchedSourcesStore: store)
        try await preview(appState)
        let probe = holdFirstProbe(of: appState)
        let copy = Task { await appState.startTransfer() }
        await probe.waitUntilAsked()

        await appState.reviewAndImportWatchedSource(id: source.id)
        let imported = await waitForCondition { self.harness.runSessionStore.status == .dryRunFinished }
        XCTAssertTrue(imported && appState.hasActiveWatchedImport, "Setup for the test")
        let before = harness.engine.preflightConfigurations.count
        await probe.answer(absent: nil)
        await copy.value

        XCTAssertEqual(harness.engine.preflightConfigurations.count, before)
    }

    /// The selected profile is deleted outside the app: the person's own
    /// folders come back, not the profile's left on screen.
    func testAProfileThatIsGoneBringsBackTheSavedFolders() async throws {
        let appState = try await launch()
        let card = try makeFolder("Card")
        harness.repository.profiles = [
            Profile(name: "travel", sourcePath: card.path, destinationPath: try makeFolder("Trips").path)
        ]
        appState.refreshProfiles()
        appState.useProfile(named: "travel")

        harness.repository.profiles = []
        appState.refreshProfiles()

        XCTAssertFalse(harness.setupStore.usingProfile)
        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Alpha", "Beta"])
        XCTAssertNotEqual(harness.setupStore.sourcePath, card.path)
    }

    func testARemoveStillWaitingNeverShowsTheListOverAProfileChosenMeanwhile() async throws {
        harness.folderAccessService.bookmarkResolutionFailures = ["manual.sourceItem.2"]
        let appState = try await launch(extra: "Gamma")
        let card = try makeFolder("Card")
        harness.repository.profiles = [
            Profile(name: "travel", sourcePath: card.path, destinationPath: try makeFolder("Trips").path)
        ]
        appState.refreshProfiles()
        let probe = holdFirstProbe(of: appState)
        let remove = Task { await appState.removeUnreachableSource(self.harness.setupStore.unreachableSources[0]) }
        await probe.waitUntilAsked()

        appState.useProfile(named: "travel")
        await probe.answer(absent: nil)
        await remove.value

        XCTAssertEqual(harness.setupStore.sourcePath, card.path)
        XCTAssertEqual(harness.preferencesStore.manualSourceItemPaths.count, 3, "Nothing was removed")
    }

    // MARK: - A share that is only slow

    func testALateAnswerClearsTheBlockByItself() async throws {
        let appState = try await launch()
        let share = await checkSlowFolder("Beta", of: appState)

        await share.wake()

        let cleared = await waitForCondition(timeoutNanoseconds: 5_000_000_000) {
            self.harness.setupStore.unreachableSources.isEmpty
        }
        XCTAssertTrue(cleared, "Nothing else has to happen")
        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Alpha", "Beta"])
        XCTAssertTrue(appState.canStartRun)
    }

    /// One more look per question, not one after another for as long as the
    /// share stays slow.
    func testAShareThatStaysSlowIsLookedAtOnlyOnceMore() async throws {
        let appState = try await launch()
        let share = await checkSlowFolder("Beta", of: appState)

        await share.answer()
        await share.waitUntilAsked(times: 2)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        await share.answer()
        try await Task.sleep(nanoseconds: 300_000_000)

        let asked = await share.asked
        XCTAssertEqual(asked, 2)
        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Beta"])
        await share.answer()
    }

    func testALateAnswerChangesNothingDuringARun() async throws {
        let appState = try await launch()
        let share = await checkSlowFolder("Beta", of: appState)
        await startARun()

        await share.answer()
        try await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Beta"])
        let asked = await share.asked
        XCTAssertEqual(asked, 1)
    }

    /// An import keeps its own preview.
    func testALateAnswerLeavesAPendingImportAlone() async throws {
        let watched = try makeFolder("Watched")
        let source = WatchedSource(path: watched.path, label: "watched")
        let store = WatchedSourcesStore()
        store.insert(source)
        store.setAvailability(id: source.id, .available)
        harness.preferencesStore.storeBookmark(FolderBookmark(
            key: SourceWatchCoordinator.bookmarkKey(for: source.id), path: watched.path, data: Data(watched.path.utf8)
        ))
        let appState = try await launch(watchedSourcesStore: store)
        let share = await checkSlowFolder("Beta", of: appState)
        await appState.reviewAndImportWatchedSource(id: source.id)
        XCTAssertTrue(appState.hasActiveWatchedImport, "Setup for the test")

        await share.answer()
        try await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), ["Beta"])
        XCTAssertTrue(appState.hasActiveWatchedImport)
    }

    // MARK: - The profile changed while an edit waited

    func testAnAddMadeOnAProfileDoesNotReplaceTheListOnceTheProfileIsCleared() async throws {
        let appState = try await launchOnAProfile()
        let delta = try makeFolder("Delta")
        let probe = holdProbe(of: appState, count: 1)
        let add = Task { await appState.addSourceItems([delta]) }
        await probe.waitUntilAsked()

        appState.clearSelectedProfile()
        await probe.answer(absent: nil)
        await add.value

        XCTAssertFalse(harness.setupStore.usingProfile)
        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Alpha", "Beta"])
        XCTAssertEqual(savedNames(), ["Alpha", "Beta"])
    }

    func testAnAddMadeOnOneProfileIsNotAppliedToAnother() async throws {
        let appState = try await launchOnAProfile()
        let delta = try makeFolder("Delta")
        let probe = holdProbe(of: appState, count: 1)
        let add = Task { await appState.addSourceItems([delta]) }
        await probe.waitUntilAsked()

        appState.useProfile(named: "work")
        await probe.answer(absent: nil)
        await add.value

        XCTAssertEqual(harness.setupStore.selectedProfileName, "work")
        XCTAssertEqual(harness.setupStore.sourcePath, root.appendingPathComponent("Work").path)
        XCTAssertEqual(harness.setupStore.destinationPath, root.appendingPathComponent("Work Library").path)
        XCTAssertEqual(savedNames(), ["Alpha", "Beta"])
    }

    /// The second add waits its turn behind the first.
    func testAQueuedAddMadeOnOneProfileIsNotAppliedToAnother() async throws {
        let appState = try await launchOnAProfile()
        let delta = try makeFolder("Delta")
        let epsilon = try makeFolder("Epsilon")
        let probe = holdProbe(of: appState, count: 1)
        let first = Task { await appState.addSourceItems([delta]) }
        await probe.waitUntilAsked()
        let second = Task { await appState.addSourceItems([epsilon]) }
        try await Task.sleep(nanoseconds: 100_000_000)

        appState.useProfile(named: "work")
        await probe.answer(absent: nil)
        await first.value
        await second.value

        XCTAssertEqual(harness.setupStore.selectedProfileName, "work")
        XCTAssertEqual(savedNames(), ["Alpha", "Beta"])
    }

    /// Two adds in a row on a profile both count: the first leaves it.
    func testAQueuedAddFollowsTheOneThatLeftTheProfile() async throws {
        let appState = try await launchOnAProfile()
        let delta = try makeFolder("Delta")
        let epsilon = try makeFolder("Epsilon")
        let probe = holdProbe(of: appState, count: 1)
        let first = Task { await appState.addSourceItems([delta]) }
        await probe.waitUntilAsked()
        let second = Task { await appState.addSourceItems([epsilon]) }
        try await Task.sleep(nanoseconds: 100_000_000)

        await probe.answer(absent: nil)
        await first.value
        await second.value

        XCTAssertEqual(savedNames(), ["Travel", "Delta", "Epsilon"])
    }

    func testARemoveMadeOnAProfileDoesNotEmptyTheListOnceTheProfileIsCleared() async throws {
        let appState = try await launchOnAProfile()
        let shown = URL(fileURLWithPath: harness.setupStore.sourcePath)
        let probe = holdProbe(of: appState, count: 1)
        let remove = Task { await appState.removeSourceItem(shown) }
        await probe.waitUntilAsked()

        appState.clearSelectedProfile()
        await probe.answer(absent: nil)
        await remove.value

        XCTAssertEqual(harness.setupStore.sourceItems.map(\.lastPathComponent), ["Alpha", "Beta"])
        XCTAssertEqual(savedNames(), ["Alpha", "Beta"])
    }

    func testADestinationChosenOnAProfileIsNotAppliedOnceTheProfileIsCleared() async throws {
        let appState = try await launchOnAProfile()
        let other = try makeFolder("Other Library")
        let probe = holdProbe(of: appState, count: 1)
        let choose = Task { await appState.selectDestinationFolder(other) }
        await probe.waitUntilAsked()

        appState.clearSelectedProfile()
        await probe.answer(absent: nil)
        await choose.value

        XCTAssertEqual(savedNames(), ["Alpha", "Beta"])
        XCTAssertEqual(harness.setupStore.destinationPath, root.appendingPathComponent("Library").path)
    }

    /// The selected profile is deleted outside the app while a run is going:
    /// Setup must not show its folder as the person's own, unlisted.
    func testRefreshingProfilesDuringARunChangesNothing() async throws {
        let appState = try await launchOnAProfile()
        await startARun()
        harness.repository.profiles = []

        appState.refreshProfiles()

        XCTAssertEqual(harness.setupStore.selectedProfileName, "travel")
        XCTAssertEqual(harness.setupStore.profiles.map(\.name), ["travel", "work"])
    }

    // MARK: - Fixtures

    /// Alpha and Beta saved (plus `extra`), a destination, then a launch.
    private func launch(
        metered: Bool = false,
        extra: String? = nil,
        watchedSourcesStore: WatchedSourcesStore? = nil
    ) async throws -> AppState {
        let folders = try (["Alpha", "Beta"] + [extra].compactMap { $0 }).map(makeFolder)
        for (index, folder) in folders.enumerated() {
            harness.preferencesStore.storeBookmark(FolderBookmark(
                key: "manual.sourceItem.\(index)", path: folder.path, data: Data(folder.path.utf8)
            ))
        }
        harness.preferencesStore.manualSourceItemPaths = folders.map(\.path)
        let appState = metered
            ? makeMeteredState()
            : harness.makeAppState(watchedSourcesStore: watchedSourcesStore)
        let restored = await waitForCondition { self.harness.setupStore.sourceItems.count == 2 }
        XCTAssertTrue(restored)
        return appState
    }

    private func makeMeteredState() -> AppState {
        let ledger = InMemoryTrialLedger()
        let trialStore = TrialStatusStore(ledger: ledger)
        trialStore.refresh(entitlement: .locked, accountKey: "gate")
        return AppState(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            runLogStore: harness.runLogStore,
            historyStore: harness.historyStore,
            runSessionStore: harness.runSessionStore,
            deduplicateSessionStore: harness.deduplicateSessionStore,
            photosImportStore: PhotosImportStore(
                access: AppStatePhotosAccessStub(), catalog: AppStatePhotosCatalogStub(),
                exporter: AppStatePhotosExporterStub(), stagingParentURL: harness.photosStagingParent
            ),
            guardianStore: harness.makeGuardianStore(),
            verifyStore: harness.makeVerifyStore(),
            folderAccessService: harness.folderAccessService,
            finderService: harness.finderService,
            profilesRepository: harness.repository,
            trialStatusStore: trialStore,
            isAppStoreChannel: true,
            volumeClassifier: AppStateHarness.localClassifier
        )
    }

    private func setupModel() -> SetupScreenModel {
        SetupScreenModel(
            setupStore: harness.setupStore, preferencesStore: harness.preferencesStore, isRunInProgress: false
        )
    }

    /// A whole copy of the launched folders, run to its end.
    private func finishACopy(_ appState: AppState) async throws {
        let source = harness.setupStore.sourcePath
        let destination = harness.setupStore.destinationPath
        harness.engine.preflightResult = .success(RunPreflight(
            configuration: RunConfiguration(mode: .transfer, sourcePath: source, destinationPath: destination),
            resolvedSourcePath: source,
            resolvedDestinationPath: destination
        ))
        harness.engine.startMode = .events([
            .complete(RunSummary(
                status: .finished, title: "Transfer complete", metrics: RunMetrics(copiedCount: 1),
                artifacts: RunArtifactPaths(destinationRoot: destination)
            ))
        ])
        await appState.startTransfer()
        appState.confirmRunPrompt()
        let copied = await waitForCondition { self.harness.runSessionStore.summary?.status == .finished }
        XCTAssertTrue(copied)
    }

    private func preview(_ appState: AppState) async throws {
        await appState.startPreview()
        let finished = await waitForCondition { self.harness.runSessionStore.status == .dryRunFinished }
        XCTAssertTrue(finished)
    }

    /// Looks at the folders while `name` takes longer than the limit to
    /// answer, so it ends up listed as unreachable.
    private func checkSlowFolder(_ name: String, of appState: AppState) async -> SlowFolder {
        let share = SlowFolder(name)
        appState.sourceProbeTimeout = .milliseconds(500)
        appState.sourcePresenceProbe = { path in await share.isPresent(path) }
        await appState.recheckSourceReachability()
        XCTAssertEqual(harness.setupStore.unreachableSources.map(\.name), [name], "Setup for the test")
        return share
    }

    /// Dropping a folder during `settle` because another listed folder now covers it
    /// must also remove that folder from `PreferencesStore` so it does not come back later.
    func testSettlingCoveredFolderPersistsRemovalToPreferences() async throws {
        let outer = try makeFolder("Outer")
        let moved = try makeFolder("Moved")
        let inside = outer.appendingPathComponent("Moved", isDirectory: true)

        let first = harness.makeAppState()
        await first.addSourceItems([outer, moved])
        XCTAssertEqual(savedNames(), ["Outer", "Moved"])

        // Move `Moved` inside `Outer` so `Outer` now covers it, and update the mock bookmark target.
        try FileManager.default.moveItem(at: moved, to: inside)
        harness.folderAccessService.resolvedBookmarks["manual.sourceItem.1"] = ResolvedFolderBookmark(
            url: inside,
            refreshedBookmark: nil
        )

        let second = harness.makeAppState()
        XCTAssertEqual(second.setupStore.sourceItems.map(\.lastPathComponent), ["Outer"])
        XCTAssertEqual(savedNames(), ["Outer"], "Dropped covered folder must be removed from preferences")
    }

    /// An unrelated `manual.source` bookmark that resolved elsewhere (e.g. Trash) must not
    /// replace `lastManualSourcePath`.
    func testPlainFolderDoesNotHijackUnrelatedMovedBookmark() async throws {
        let chosen = try makeFolder("Chosen")
        let unrelated = try makeFolder("Unrelated")
        harness.preferencesStore.lastManualSourcePath = chosen.path
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.source", path: unrelated.path, data: Data([0x09]))
        )
        harness.folderAccessService.resolvedBookmarks["manual.source"] = ResolvedFolderBookmark(
            url: URL(fileURLWithPath: "/Users/someone/.Trash/Unrelated"),
            refreshedBookmark: nil
        )

        let appState = harness.makeAppState()
        XCTAssertEqual(appState.setupStore.sourceItems.map(\.path), [chosen.path])
        XCTAssertTrue(appState.setupStore.unreachableSources.isEmpty)
    }

    private func startARun() async {
        harness.engine.startMode = .pending
        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/a", destinationPath: "/tmp/b")
        harness.engine.preflightResult = .success(
            RunPreflight(configuration: configuration, resolvedSourcePath: "/tmp/a", resolvedDestinationPath: "/tmp/b")
        )
        await harness.runSessionStore.requestRun(mode: .transfer, configuration: configuration)
        XCTAssertTrue(harness.runSessionStore.isRunning, "Setup for the test")
    }

    /// Alpha and Beta saved, with the profile "travel" selected over them;
    /// "work" is there to switch to.
    private func launchOnAProfile() async throws -> AppState {
        let appState = try await launch()
        harness.repository.profiles = [
            Profile(name: "travel", sourcePath: try makeFolder("Travel").path,
                    destinationPath: try makeFolder("Travel Library").path),
            Profile(name: "work", sourcePath: try makeFolder("Work").path,
                    destinationPath: try makeFolder("Work Library").path),
        ]
        appState.refreshProfiles()
        appState.useProfile(named: "travel")
        XCTAssertTrue(harness.setupStore.usingProfile, "Setup for the test")
        return appState
    }

    private func savedNames() -> [String] {
        harness.preferencesStore.manualSourceItemPaths.map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    private func holdProbe(of appState: AppState, count: Int) -> HeldProbe {
        let probe = HeldProbe(holding: count)
        appState.sourceProbeTimeout = .seconds(60)
        appState.sourcePresenceProbe = { path in await probe.isPresent(path) }
        return probe
    }

    private func holdFirstProbe(of appState: AppState) -> HeldProbe {
        holdProbe(of: appState, count: harness.setupStore.sourceItems.count + harness.setupStore.unreachableSources.count)
    }

    private func makeFolder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }
}
