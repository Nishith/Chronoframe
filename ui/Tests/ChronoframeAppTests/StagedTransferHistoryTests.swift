#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import XCTest
@testable import ChronoframeApp

/// chronoframe-planning#88: a copy from several folders is staged into one
/// internal folder. Its files still count, and the staging folder is never
/// offered as a source.
@MainActor
final class StagedTransferHistoryTests: XCTestCase {
    private var root: URL!
    private var stagingDirectory: URL?

    override func setUp() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("staged-transfer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = base.resolvingSymlinksInPath()
    }

    override func tearDown() async throws {
        if let stagingDirectory { DroppedItemStager().cleanup(stagingDirectory: stagingDirectory) }
        try? FileManager.default.removeItem(at: root)
    }

    func testACopyFromTwoFoldersAddsToTheArchivedCount() async throws {
        let harness = try await finishedCopy(of: ["Card", "Phone"], copiedCount: 24)

        XCTAssertEqual(archivedCount(harness), 24)
        XCTAssertFalse(
            harness.historyStore.transferredSources.contains { DroppedItemStager.isStagingPath($0.sourcePath) },
            "A staging folder must never be offered as a source"
        )
    }

    func testEachChosenFolderIsRecordedWithItsOwnCount() async throws {
        let harness = try await finishedCopy(
            of: ["Card", "Phone", "Empty"],
            copiedCount: 3,
            copied: ["Card/a.jpg", "Card/b.jpg", "Phone/c.jpg"]
        )

        let records = harness.historyStore.reusableSources
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: records.map { (URL(fileURLWithPath: $0.sourcePath).lastPathComponent, $0.totalCopiedCount) }),
            ["Card": 2, "Phone": 1, "Empty": 0]
        )
        XCTAssertEqual(archivedCount(harness), 3)
    }

    func testADroppedFileIsCountedButNotOfferedAsASource() async throws {
        let harness = try await finishedCopy(
            of: ["Card", "loose.jpg"],
            copiedCount: 2,
            copied: ["Card/a.jpg", "loose.jpg"]
        )

        XCTAssertEqual(archivedCount(harness), 2)
        XCTAssertEqual(harness.historyStore.reusableSources.map(\.sourcePath), [root.appendingPathComponent("Card").path])
    }

    /// An Apple Photos import copies from a staging folder that is deleted
    /// afterwards.
    func testAPhotosImportIsCountedButItsStagingFolderIsNeverOffered() async throws {
        let staging = try makeItem("photos_import_staging/\(UUID().uuidString)")
        let photo = try makeItem("photos_import_staging/\(staging.lastPathComponent)/IMG_1.jpg")

        let harness = try await finishedRun(
            from: staging.path,
            destination: try makeItem("Library").path,
            copiedCount: 1,
            assetIdentifiers: [photo.path: "asset-1"]
        )

        XCTAssertEqual(archivedCount(harness), 1)
        XCTAssertEqual(harness.historyStore.reusableSources.map(\.sourcePath), [])
    }

    // MARK: - Fixtures

    /// The number the sidebar and Run History show as archived.
    private func archivedCount(_ harness: AppStateHarness) -> Int {
        harness.historyStore.transferredSources.reduce(0) { $0 + $1.totalCopiedCount }
    }

    private func makeItem(_ relativePath: String) throws -> URL {
        let url = root.appendingPathComponent(relativePath)
        if url.pathExtension.isEmpty {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } else {
            try Data("photo".utf8).write(to: url)
        }
        return url
    }

    /// Runs a finished copy of the staged items; `copied` names the files its
    /// Copy Summary lists as copied.
    private func finishedCopy(
        of items: [String],
        copiedCount: Int,
        copied: [String]? = nil
    ) async throws -> AppStateHarness {
        let urls = try items.map(makeItem)
        let destination = try makeItem("Library")
        let staged = try DroppedItemStager().stage(urls: urls).sourceDirectory
        stagingDirectory = staged

        var outcomeRecordPath: String?
        if let copied {
            outcomeRecordPath = try writeOutcomeRecord(
                copied: copied.map { root.appendingPathComponent($0).path },
                sourceRoot: staged.path,
                destinationRoot: destination.path
            )
        }

        return try await finishedRun(
            from: staged.path,
            destination: destination.path,
            copiedCount: copiedCount,
            outcomeRecordPath: outcomeRecordPath
        )
    }

    private func finishedRun(
        from sourcePath: String,
        destination: String,
        copiedCount: Int,
        outcomeRecordPath: String? = nil,
        assetIdentifiers: [String: String] = [:]
    ) async throws -> AppStateHarness {
        let harness = AppStateHarness()
        let configuration = RunConfiguration(
            mode: .transfer,
            sourcePath: sourcePath,
            destinationPath: destination,
            sourceAssetIdentifiers: assetIdentifiers
        )
        harness.engine.preflightResult = .success(
            RunPreflight(
                configuration: configuration,
                resolvedSourcePath: sourcePath,
                resolvedDestinationPath: destination
            )
        )
        harness.engine.startMode = .events([
            .complete(
                RunSummary(
                    status: .finished,
                    title: "Done",
                    metrics: RunMetrics(plannedCount: copiedCount, copiedCount: copiedCount),
                    artifacts: RunArtifactPaths(
                        destinationRoot: destination,
                        outcomeRecordPath: outcomeRecordPath
                    )
                )
            )
        ])
        await harness.runSessionStore.requestRun(mode: .transfer, configuration: configuration)
        if harness.runSessionStore.prompt != nil { harness.runSessionStore.confirmPrompt() }
        let finished = await waitForCondition { harness.runSessionStore.status == .finished }
        XCTAssertTrue(finished, "status is \(harness.runSessionStore.status)")
        // The record is written after the run finishes; an empty history times out.
        _ = await waitForCondition { !harness.historyStore.transferredSources.isEmpty }
        return harness
    }

    private func writeOutcomeRecord(copied: [String], sourceRoot: String, destinationRoot: String) throws -> String {
        let record = RunOutcomeRecord(
            runID: UUID(),
            scope: .full,
            sourceKind: .folder,
            receiptRelativePaths: [],
            sourceRoot: sourceRoot,
            destinationRoot: destinationRoot,
            startedAt: Date(),
            finishedAt: Date(),
            runStatus: "finished",
            items: copied.map { path in
                RunOutcomeItem(
                    sourcePath: path,
                    sourceName: URL(fileURLWithPath: path).lastPathComponent,
                    role: .media,
                    outcome: .copiedVerified
                )
            },
            exclusions: RunDiscoveryExclusions()
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let url = root.appendingPathComponent("run_outcome_test.json")
        try encoder.encode(record).write(to: url)
        return url.path
    }
}
