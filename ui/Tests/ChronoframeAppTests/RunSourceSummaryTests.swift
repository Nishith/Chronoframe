#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import XCTest
@testable import ChronoframeApp

/// The From line on Preview & Copy when several folders are organized together
/// (chronoframe-planning#86). They are staged into one internal folder, whose
/// path must never be shown.
@MainActor
final class RunSourceSummaryTests: XCTestCase {
    private var root: URL!
    private var stagingDirectory: URL?

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("run-source-summary-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
    }

    override func tearDown() async throws {
        if let stagingDirectory { DroppedItemStager().cleanup(stagingDirectory: stagingDirectory) }
        try? FileManager.default.removeItem(at: root)
    }

    func testPreviewNamesTheFolders() async throws {
        let model = try await finishedRun(mode: .preview, status: .dryRunFinished, folders: ["Card", "Phone"])
        XCTAssertEqual(model.sourceSummaryValue, "Card, Phone")
    }

    /// Choosing other folders deletes the staging folder; the finished run
    /// still has to say which folders it was about.
    func testFinishedCopyNamesTheFoldersAfterTheStagingFolderIsGone() async throws {
        let model = try await finishedRun(mode: .transfer, status: .finished, folders: ["Card", "Phone"], removeStaging: true)
        XCTAssertEqual(model.sourceSummaryValue, "Card, Phone")
    }

    func testManyFoldersAreCounted() async throws {
        let model = try await finishedRun(mode: .preview, status: .dryRunFinished, folders: ["A", "B", "C", "D"])
        XCTAssertEqual(model.sourceSummaryValue, "4 folders")
    }

    func testFoldersWithTheSameNameAreCounted() async throws {
        let model = try await finishedRun(mode: .preview, status: .dryRunFinished, folders: ["One/DCIM", "Two/DCIM"])
        XCTAssertEqual(model.sourceSummaryValue, "2 folders")
    }

    func testAnUnreadableFolderListStillHidesTheStagingPath() async {
        let staged = DroppedItemStager.stagingRoot.appendingPathComponent("drop-missing-\(UUID().uuidString)").path
        let model = await model(mode: .preview, status: .dryRunFinished, sourcePath: staged)
        XCTAssertEqual(model.sourceSummaryValue, "Folders added")
    }

    func testOneFolderStillShowsItsPath() async {
        let model = await model(mode: .preview, status: .dryRunFinished, sourcePath: "/Volumes/Card")
        XCTAssertEqual(model.sourceSummaryValue, "/Volumes/Card")
    }

    private func finishedRun(
        mode: RunMode,
        status: RunStatus,
        folders: [String],
        removeStaging: Bool = false
    ) async throws -> RunWorkspaceModel {
        let urls = try folders.map { name -> URL in
            let url = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let stager = DroppedItemStager()
        let staged = try stager.stage(urls: urls).sourceDirectory
        stagingDirectory = staged
        return await model(mode: mode, status: status, sourcePath: staged.path) {
            if removeStaging { stager.cleanup(stagingDirectory: staged) }
        }
    }

    private func model(
        mode: RunMode,
        status: RunStatus,
        sourcePath: String,
        afterRun: () -> Void = {}
    ) async -> RunWorkspaceModel {
        let harness = AppStateHarness()
        let configuration = RunConfiguration(mode: mode, sourcePath: sourcePath, destinationPath: "/tmp/destination")
        harness.engine.preflightResult = .success(
            RunPreflight(
                configuration: configuration,
                resolvedSourcePath: sourcePath,
                resolvedDestinationPath: "/tmp/destination"
            )
        )
        harness.engine.startMode = .events([
            .complete(
                RunSummary(
                    status: status,
                    title: "Done",
                    metrics: RunMetrics(plannedCount: 1),
                    artifacts: RunArtifactPaths(destinationRoot: "/tmp/destination")
                )
            )
        ])
        await harness.runSessionStore.requestRun(mode: mode, configuration: configuration)
        if harness.runSessionStore.prompt != nil { harness.runSessionStore.confirmPrompt() }
        let finished = await waitForCondition { harness.runSessionStore.status == status }
        XCTAssertTrue(finished, "status is \(harness.runSessionStore.status)")
        afterRun()
        return RunWorkspaceModel(
            runSessionStore: harness.runSessionStore,
            runLogStore: harness.runLogStore,
            historyStore: harness.historyStore,
            canStartRun: true
        )
    }
}
