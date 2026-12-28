#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import Foundation
import XCTest
@testable import ChronoframeApp

final class HistoryCoordinatorTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-coordinator-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = base.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func makeFolder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    /// History reuses a folder through `SetupCoordinator`, which owns the list.
    @MainActor
    private func replacing(_ harness: AppStateHarness) -> @MainActor (String) async -> Void {
        let setup = SetupCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            folderAccessService: harness.folderAccessService,
            profilesRepository: harness.repository,
            droppedItemStager: DroppedItemStager(stagingRoot: root.appendingPathComponent("drops", isDirectory: true)),
            bookmarkPathResolver: BookmarkPathResolver(
                preferencesStore: harness.preferencesStore,
                folderAccessService: harness.folderAccessService
            ),
            navigate: { _ in },
            setTransientErrorMessage: { _ in }
        )
        return { await setup.replaceSources(withPath: $0) }
    }

    @MainActor
    func testHistoryActionsOpenRevealReuseAndForgetRecords() async throws {
        let harness = AppStateHarness()
        var route: AppRoute?
        let coordinator = HistoryCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            runSessionStore: harness.runSessionStore,
            deduplicateSessionStore: harness.deduplicateSessionStore,
            finderService: harness.finderService,
            navigate: { route = $0 },
            replaceSources: replacing(harness)
        )
        let card = try makeFolder("Card")

        let entry = RunHistoryEntry(
            kind: .runLog,
            title: "Run Log",
            path: "/tmp/destination/.organize_log.txt",
            createdAt: Date()
        )
        let record = TransferredSourceRecord(
            sourcePath: card.path,
            firstTransferredAt: Date(),
            lastTransferredAt: Date(),
            runCount: 1,
            lastCopiedCount: 10,
            totalCopiedCount: 10
        )

        coordinator.openHistoryEntry(entry)
        coordinator.revealHistoryEntry(entry)
        await coordinator.useHistoricalSource(record)
        coordinator.revealTransferredSource(record)
        coordinator.forgetTransferredSource(record)

        XCTAssertEqual(harness.finderService.openedPaths, ["/tmp/destination/.organize_log.txt"])
        XCTAssertEqual(harness.finderService.revealedPaths, [
            "/tmp/destination/.organize_log.txt",
            card.path,
        ])
        XCTAssertEqual(route, .organize(.setup))
        XCTAssertEqual(harness.setupStore.sourcePath, card.path)
    }

    @MainActor
    func testUseHistoricalSourceReplacesAStaleFolderList() async throws {
        let harness = AppStateHarness()
        let coordinator = HistoryCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            runSessionStore: harness.runSessionStore,
            deduplicateSessionStore: harness.deduplicateSessionStore,
            finderService: harness.finderService,
            navigate: { _ in },
            replaceSources: replacing(harness)
        )
        let card = try makeFolder("Card")

        harness.setupStore.setSourceItems([
            URL(fileURLWithPath: "/Volumes/Old/A"),
            URL(fileURLWithPath: "/Volumes/Old/B"),
        ])
        harness.setupStore.droppedSourceLabel = "2 folders"
        harness.setupStore.droppedSourceItemCount = 2
        harness.preferencesStore.manualSourceItemPaths = ["/Volumes/Old/A", "/Volumes/Old/B"]
        harness.preferencesStore.storeBookmark(FolderBookmark(
            key: "manual.sourceItem.0", path: "/Volumes/Old/A", data: Data([1])
        ))
        harness.preferencesStore.storeBookmark(FolderBookmark(
            key: "manual.sourceItem.1", path: "/Volumes/Old/B", data: Data([2])
        ))

        let record = TransferredSourceRecord(
            sourcePath: card.path,
            firstTransferredAt: Date(),
            lastTransferredAt: Date(),
            runCount: 1,
            lastCopiedCount: 10,
            totalCopiedCount: 10
        )
        await coordinator.useHistoricalSource(record)

        XCTAssertEqual(harness.setupStore.sourceItems.map(\.path), [card.path])
        XCTAssertFalse(harness.setupStore.usingDroppedSource)
        XCTAssertEqual(harness.setupStore.droppedSourceItemCount, 0)
        XCTAssertEqual(harness.preferencesStore.manualSourceItemPaths, [card.path])
        XCTAssertTrue(harness.preferencesStore.bookmarkKeys(withPrefix: "manual.sourceItem.").isEmpty)
    }

    /// The chosen folder's only saved authorization can be a folder-list
    /// bookmark. It must become `manual.source` before the list keys go, or
    /// the folder cannot be reopened after the session scope is dropped.
    @MainActor
    func testUseHistoricalSourceKeepsTheListBookmarkOfTheChosenFolder() async throws {
        let harness = AppStateHarness()
        let coordinator = HistoryCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            runSessionStore: harness.runSessionStore,
            deduplicateSessionStore: harness.deduplicateSessionStore,
            finderService: harness.finderService,
            navigate: { _ in },
            replaceSources: replacing(harness)
        )
        let chosen = try makeFolder("B")

        harness.preferencesStore.storeBookmark(FolderBookmark(
            key: "manual.source", path: "/Volumes/Old/A", data: Data([9])
        ))
        harness.preferencesStore.manualSourceItemPaths = ["/Volumes/Old/A", chosen.path]
        harness.preferencesStore.storeBookmark(FolderBookmark(
            key: "manual.sourceItem.0", path: "/Volumes/Old/A", data: Data([1])
        ))
        harness.preferencesStore.storeBookmark(FolderBookmark(
            key: "manual.sourceItem.1", path: chosen.path, data: Data([2])
        ))

        let record = TransferredSourceRecord(
            sourcePath: chosen.path,
            firstTransferredAt: Date(),
            lastTransferredAt: Date(),
            runCount: 1,
            lastCopiedCount: 10,
            totalCopiedCount: 10
        )
        await coordinator.useHistoricalSource(record)

        let manual = harness.preferencesStore.bookmark(for: "manual.source")
        XCTAssertEqual(manual?.path, chosen.path)
        XCTAssertEqual(manual?.data, Data([2]), "The list bookmark carries the folder's authorization")
        XCTAssertTrue(harness.preferencesStore.bookmarkKeys(withPrefix: "manual.sourceItem.").isEmpty)
        XCTAssertEqual(harness.setupStore.sourceItems.map(\.path), [chosen.path])
    }
}
