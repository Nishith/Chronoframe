#if canImport(ChronoframeAppCore)
@testable import ChronoframeAppCore
#endif
import Foundation
import XCTest
@testable import ChronoframeApp

final class RunCoordinatorTests: XCTestCase {
    @MainActor
    func testStartPreviewSelectsRunAndFinderActionsUseArtifacts() async {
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
        var route: AppRoute?
        let coordinator = RunCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            runSessionStore: harness.runSessionStore,
            finderService: harness.finderService,
            showSettingsWindowAction: {},
            navigate: { route = $0 },
            canStartRun: { true }
        )

        await coordinator.startPreview()
        let finished = await waitForCondition { harness.runSessionStore.summary != nil }

        XCTAssertTrue(finished)
        XCTAssertEqual(route, .organize(.run))
        XCTAssertEqual(harness.engine.startConfigurations.count, 1)

        coordinator.openDestination()
        coordinator.openReport()
        coordinator.openLogsDirectory()

        XCTAssertEqual(harness.finderService.openedPaths, [
            "/tmp/destination",
            "/tmp/destination/.organize_logs/dry_run_report.csv",
            "/tmp/destination/.organize_logs",
        ])
    }

    @MainActor
    func testStartTransferPromptRoutingDismissalAndSettingsStayWired() async {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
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
        var route: AppRoute?
        var settingsOpened = 0
        let coordinator = RunCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            runSessionStore: harness.runSessionStore,
            finderService: harness.finderService,
            showSettingsWindowAction: { settingsOpened += 1 },
            navigate: { route = $0 },
            canStartRun: { true }
        )

        await coordinator.startTransfer()
        XCTAssertEqual(route, .organize(.run))
        XCTAssertEqual(harness.runSessionStore.prompt?.kind, .resumePendingJobs)

        coordinator.confirmRunPrompt()
        let finished = await waitForCondition { harness.runSessionStore.summary?.status == .finished }
        XCTAssertTrue(finished)
        XCTAssertEqual(harness.engine.resumeConfigurations.count, 1)

        coordinator.openSettingsWindow()
        XCTAssertEqual(settingsOpened, 1)

        harness.engine.preflightResult = .success(
            RunPreflight(
                configuration: RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: "/tmp/destination"),
                resolvedSourcePath: "/tmp/source",
                resolvedDestinationPath: "/tmp/destination"
            )
        )

        await coordinator.startTransfer()
        XCTAssertEqual(harness.runSessionStore.prompt?.kind, .confirmTransfer)
        coordinator.dismissRunPrompt()
        XCTAssertNil(harness.runSessionStore.prompt)
        XCTAssertEqual(harness.runSessionStore.status, .idle)
    }

    // MARK: - Watched-source import context

    @MainActor
    private func makeCoordinator(
        harness: AppStateHarness,
        reportTransientError: @escaping @MainActor (String) -> Void = { _ in }
    ) -> RunCoordinator {
        RunCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            runSessionStore: harness.runSessionStore,
            finderService: harness.finderService,
            showSettingsWindowAction: {},
            navigate: { _ in },
            canStartRun: { true },
            reportTransientError: reportTransientError
        )
    }

    private func makeWatchedContext(
        sourcePath: String = "/tmp/watched-src",
        destinationPath: String
    ) -> WatchedImportContext {
        let id = UUID()
        return WatchedImportContext(
            sourceID: id,
            sourceURL: URL(fileURLWithPath: sourcePath, isDirectory: true),
            sourceBookmark: FolderBookmark(key: "watched.\(id.uuidString).source", path: sourcePath, data: Data()),
            destinationPath: destinationPath,
            destinationBookmarkKeys: ["manual.destination"],
            capturedStamps: [:],
            scanGeneration: 1
        )
    }

    /// Regression for the profile-destination hazard: a watched import
    /// requested while a profile is active must run against the context's
    /// pinned paths with no profile name (so profile resolution cannot
    /// rewrite them) and must leave Setup and the profile selection
    /// untouched — the old clear-profile approach restored the manual
    /// destination and could retarget the import.
    @MainActor
    func testWatchedImportPreviewPinsContextPathsAndLeavesProfileSetupUntouched() async {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/profile-src"
        harness.setupStore.destinationPath = "/tmp/profile-dest"
        harness.setupStore.selectedProfileName = "camera"

        let coordinator = makeCoordinator(harness: harness)
        // The active destination at click time is the profile's.
        let context = makeWatchedContext(destinationPath: "/tmp/profile-dest")

        await coordinator.startPreview(importContext: context)
        let finished = await waitForCondition { harness.runSessionStore.summary != nil }
        XCTAssertTrue(finished)

        let requested = harness.engine.preflightConfigurations.last
        XCTAssertEqual(requested?.sourcePath, "/tmp/watched-src")
        XCTAssertEqual(requested?.destinationPath, "/tmp/profile-dest")
        XCTAssertNil(requested?.profileName, "Watched imports never carry a profile name")

        XCTAssertEqual(harness.setupStore.sourcePath, "/tmp/profile-src", "Setup source untouched")
        XCTAssertEqual(harness.setupStore.destinationPath, "/tmp/profile-dest", "Setup destination untouched")
        XCTAssertEqual(harness.setupStore.selectedProfileName, "camera", "Profile selection untouched")
        XCTAssertNotNil(coordinator.activeWatchedImportContext,
                        "A successful preview keeps the context alive for the transfer")
    }

    @MainActor
    func testWatchedTransferUsesContextAndClearsItAfterCompletion() async {
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = "/tmp/watched-dest"
        let coordinator = makeCoordinator(harness: harness)
        let context = makeWatchedContext(destinationPath: "/tmp/watched-dest")

        await coordinator.startPreview(importContext: context)
        _ = await waitForCondition { harness.runSessionStore.summary != nil }

        harness.engine.preflightResult = .success(
            RunPreflight(
                configuration: RunConfiguration(mode: .transfer, sourcePath: "/tmp/watched-src", destinationPath: "/tmp/watched-dest"),
                resolvedSourcePath: "/tmp/watched-src",
                resolvedDestinationPath: "/tmp/watched-dest"
            )
        )
        harness.engine.startMode = .events([
            .complete(
                RunSummary(
                    status: .finished,
                    title: "Transfer complete",
                    metrics: RunMetrics(copiedCount: 2),
                    artifacts: RunArtifactPaths(destinationRoot: "/tmp/watched-dest")
                )
            )
        ])

        await coordinator.startTransfer()
        XCTAssertEqual(harness.runSessionStore.prompt?.kind, .confirmTransfer)
        coordinator.confirmRunPrompt()
        let finished = await waitForCondition { harness.runSessionStore.summary?.status == .finished }
        XCTAssertTrue(finished)

        let requested = harness.engine.preflightConfigurations.last
        XCTAssertEqual(requested?.mode, .transfer)
        XCTAssertEqual(requested?.sourcePath, "/tmp/watched-src")
        XCTAssertEqual(requested?.destinationPath, "/tmp/watched-dest")

        let cleared = await waitForCondition { coordinator.activeWatchedImportContext == nil }
        XCTAssertTrue(cleared, "A finished transfer consumes the import context")
    }

    /// Revalidation before mutation: if the active destination changed
    /// between the watched preview and the transfer click, the transfer
    /// cancels with a clear message — it never retargets in either
    /// direction.
    @MainActor
    func testWatchedTransferCancelsWhenDestinationChangedSincePreview() async {
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = "/tmp/watched-dest"
        var reportedErrors: [String] = []
        let coordinator = makeCoordinator(harness: harness) { reportedErrors.append($0) }
        let context = makeWatchedContext(destinationPath: "/tmp/watched-dest")

        await coordinator.startPreview(importContext: context)
        _ = await waitForCondition { harness.runSessionStore.summary != nil }
        let preflightCountAfterPreview = harness.engine.preflightConfigurations.count

        harness.setupStore.destinationPath = "/tmp/somewhere-else"

        await coordinator.startTransfer()

        XCTAssertEqual(harness.engine.preflightConfigurations.count, preflightCountAfterPreview,
                       "No run may start against a stale context")
        XCTAssertNil(harness.runSessionStore.prompt)
        XCTAssertNil(coordinator.activeWatchedImportContext)
        XCTAssertEqual(reportedErrors.count, 1)
        XCTAssertTrue(reportedErrors[0].contains("destination changed"),
                      "Message must explain why the import did not start: \(reportedErrors)")
    }

    @MainActor
    func testManualPreviewReplacesWatchedImportContext() async {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        let coordinator = makeCoordinator(harness: harness)
        let context = makeWatchedContext(destinationPath: "/tmp/destination")

        await coordinator.startPreview(importContext: context)
        _ = await waitForCondition { harness.runSessionStore.summary != nil }
        XCTAssertNotNil(coordinator.activeWatchedImportContext)

        await coordinator.startPreview()
        XCTAssertNil(coordinator.activeWatchedImportContext,
                     "A Setup-driven preview replaces any pending watched import")
    }

    @MainActor
    func testFailedWatchedPreviewInvalidatesContext() async {
        struct TestError: Error {}
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = "/tmp/watched-dest"
        harness.engine.startMode = .fails(TestError())
        let coordinator = makeCoordinator(harness: harness)
        let context = makeWatchedContext(destinationPath: "/tmp/watched-dest")

        await coordinator.startPreview(importContext: context)
        _ = await waitForCondition { harness.runSessionStore.status == .failed }

        let cleared = await waitForCondition { coordinator.activeWatchedImportContext == nil }
        XCTAssertTrue(cleared, "A failed preview invalidates the context")
    }

    // MARK: - Apple Photos import context

    @MainActor
    private func makePhotosCoordinator(
        harness: AppStateHarness,
        reportTransientError: @escaping @MainActor (String) -> Void = { _ in },
        cleanupPhotosStaging: @escaping @MainActor (PhotosImportContext) -> Void = { _ in }
    ) -> RunCoordinator {
        RunCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            runSessionStore: harness.runSessionStore,
            finderService: harness.finderService,
            showSettingsWindowAction: {},
            navigate: { _ in },
            canStartRun: { true },
            cleanupPhotosStaging: cleanupPhotosStaging,
            reportTransientError: reportTransientError
        )
    }

    private func makePhotosContext(destinationPath: String) throws -> PhotosImportContext {
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("photos-ctx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: staging.appendingPathComponent("IMG_0001.jpg"))
        return PhotosImportContext(
            importID: UUID(),
            stagingDirectoryURL: staging,
            destinationPath: destinationPath,
            destinationBookmarkKeys: ["manual.destination"],
            assetIDs: ["a-1"],
            sourceDateHints: [staging.appendingPathComponent("IMG_0001.jpg").path: SourceDateHint(
                identity: FileIdentity(size: 1, digest: "synthetic"), resolvedDate: .unknown
            )]
        )
    }

    @MainActor
    func testPhotosImportPreviewPinsStagingSourceAndNoProfile() async throws {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/profile-src"
        harness.setupStore.destinationPath = "/tmp/profile-dest"
        harness.setupStore.selectedProfileName = "camera"
        let coordinator = makePhotosCoordinator(harness: harness)
        let context = try makePhotosContext(destinationPath: "/tmp/profile-dest")
        defer { try? FileManager.default.removeItem(at: context.stagingDirectoryURL) }

        await coordinator.startPreview(photosImportContext: context)
        let finished = await waitForCondition { harness.runSessionStore.summary != nil }
        XCTAssertTrue(finished)

        let requested = harness.engine.preflightConfigurations.last
        XCTAssertEqual(requested?.sourcePath, context.stagingDirectoryURL.path,
                       "Photos imports run from the staging directory")
        XCTAssertEqual(requested?.destinationPath, "/tmp/profile-dest")
        XCTAssertNil(requested?.profileName, "Photos imports never carry a profile name")
        XCTAssertEqual(requested?.sourceDateHints, context.sourceDateHints, "Preview retains the asset date snapshot")
        XCTAssertEqual(harness.setupStore.selectedProfileName, "camera", "Setup profile untouched")
        XCTAssertNotNil(coordinator.activePhotosImportContext)
    }

    @MainActor
    func testPhotosConfigurationCarriesAssetIdentifiers() async throws {
        let harness = AppStateHarness()
        let coordinator = makePhotosCoordinator(harness: harness)
        var context = try makePhotosContext(destinationPath: "/tmp/profile-dest")
        defer { try? FileManager.default.removeItem(at: context.stagingDirectoryURL) }
        let stagedPath = context.stagingDirectoryURL.appendingPathComponent("IMG_0001.jpg").path
        context.assetIdentifiersByStagedPath = [stagedPath: "a-1"]

        await coordinator.startPreview(photosImportContext: context)
        let finished = await waitForCondition { harness.runSessionStore.summary != nil }
        XCTAssertTrue(finished)

        XCTAssertEqual(harness.engine.preflightConfigurations.last?.sourceAssetIdentifiers, [stagedPath: "a-1"])
    }

    @MainActor
    func testPhotosTransferUsesContextCleansStagingAndClears() async throws {
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = "/tmp/photos-dest"
        var cleaned: [UUID] = []
        let coordinator = makePhotosCoordinator(harness: harness, cleanupPhotosStaging: { context in
            cleaned.append(context.importID)
            try? FileManager.default.removeItem(at: context.stagingDirectoryURL)
        })
        let context = try makePhotosContext(destinationPath: "/tmp/photos-dest")

        await coordinator.startPreview(photosImportContext: context)
        _ = await waitForCondition { harness.runSessionStore.summary != nil }

        harness.engine.preflightResult = .success(
            RunPreflight(
                configuration: RunConfiguration(mode: .transfer, sourcePath: context.stagingDirectoryURL.path, destinationPath: "/tmp/photos-dest"),
                resolvedSourcePath: context.stagingDirectoryURL.path,
                resolvedDestinationPath: "/tmp/photos-dest"
            )
        )
        harness.engine.startMode = .events([
            .complete(
                RunSummary(
                    status: .finished,
                    title: "Transfer complete",
                    metrics: RunMetrics(copiedCount: 1),
                    artifacts: RunArtifactPaths(destinationRoot: "/tmp/photos-dest")
                )
            )
        ])

        await coordinator.startTransfer()
        XCTAssertEqual(harness.runSessionStore.prompt?.kind, .confirmTransfer)
        coordinator.confirmRunPrompt()
        let finished = await waitForCondition { harness.runSessionStore.summary?.status == .finished }
        XCTAssertTrue(finished)

        let requested = harness.engine.preflightConfigurations.last
        XCTAssertEqual(requested?.mode, .transfer)
        XCTAssertEqual(requested?.sourcePath, context.stagingDirectoryURL.path)
        XCTAssertEqual(requested?.sourceDateHints, context.sourceDateHints, "Confirmed execution retains the same date snapshot")

        let cleared = await waitForCondition { coordinator.activePhotosImportContext == nil }
        XCTAssertTrue(cleared, "A finished transfer consumes the Photos import context")
        XCTAssertEqual(cleaned, [context.importID], "Staging is cleaned up after the run")
        XCTAssertFalse(FileManager.default.fileExists(atPath: context.stagingDirectoryURL.path))
    }

    @MainActor
    func testPhotosTransferCancelsWhenDestinationChangedSincePreview() async throws {
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = "/tmp/photos-dest"
        var reportedErrors: [String] = []
        var cleaned: [UUID] = []
        let coordinator = makePhotosCoordinator(
            harness: harness,
            reportTransientError: { reportedErrors.append($0) },
            cleanupPhotosStaging: { cleaned.append($0.importID); try? FileManager.default.removeItem(at: $0.stagingDirectoryURL) }
        )
        let context = try makePhotosContext(destinationPath: "/tmp/photos-dest")

        await coordinator.startPreview(photosImportContext: context)
        _ = await waitForCondition { harness.runSessionStore.summary != nil }
        let preflightCountAfterPreview = harness.engine.preflightConfigurations.count

        harness.setupStore.destinationPath = "/tmp/somewhere-else"
        await coordinator.startTransfer()

        XCTAssertEqual(harness.engine.preflightConfigurations.count, preflightCountAfterPreview,
                       "No run may start against a stale context")
        XCTAssertNil(coordinator.activePhotosImportContext)
        XCTAssertEqual(cleaned, [context.importID], "Staging is cleaned up when the import is cancelled")
        XCTAssertEqual(reportedErrors.count, 1)
        XCTAssertTrue(reportedErrors[0].contains("destination changed"),
                      "Message must explain why the import did not start: \(reportedErrors)")
    }

    @MainActor
    func testPhotosImportEditedCountsFollowThePhotosRunOnly() async throws {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        let coordinator = makePhotosCoordinator(harness: harness, cleanupPhotosStaging: {
            try? FileManager.default.removeItem(at: $0.stagingDirectoryURL)
        })
        let context = try makePhotosContext(destinationPath: "/tmp/destination")
        XCTAssertNil(coordinator.photosImportEditedVersionCounts)

        await coordinator.startPreview(photosImportContext: context, editedVersionCounts: nil)
        XCTAssertNil(coordinator.photosImportEditedVersionCounts, "Edited versions off: nothing to show")
        _ = await waitForCondition { harness.runSessionStore.summary != nil }

        let counts = PhotosImportEditedVersionCounts(
            includedEditedVersions: true, originals: 1, editedVersions: 1, couldNotSave: 0, notIncluded: 0
        )
        await coordinator.startPreview(photosImportContext: context, editedVersionCounts: counts)
        XCTAssertEqual(coordinator.photosImportEditedVersionCounts, counts)

        _ = await waitForCondition { harness.runSessionStore.summary != nil }
        await coordinator.startPreview()
        XCTAssertNil(coordinator.photosImportEditedVersionCounts, "A run from another source never shows them")
    }

    // Pins the Setup-driven preview on purpose; Rebuild Preview keeps the import (1a7a1afb,
    // chronoframe-planning#97).
    @MainActor
    func testManualPreviewDiscardsPhotosImportContext() async throws {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        var cleaned: [UUID] = []
        let coordinator = makePhotosCoordinator(harness: harness, cleanupPhotosStaging: {
            cleaned.append($0.importID)
            try? FileManager.default.removeItem(at: $0.stagingDirectoryURL)
        })
        let context = try makePhotosContext(destinationPath: "/tmp/destination")

        await coordinator.startPreview(photosImportContext: context)
        _ = await waitForCondition { harness.runSessionStore.summary != nil }
        XCTAssertNotNil(coordinator.activePhotosImportContext)

        await coordinator.startPreview()
        XCTAssertNil(coordinator.activePhotosImportContext,
                     "A Setup-driven preview replaces any pending Photos import")
        XCTAssertEqual(cleaned, [context.importID])
    }

    @MainActor
    func testFailedPhotosPreviewCleansStagingAndClears() async throws {
        struct TestError: Error {}
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = "/tmp/photos-dest"
        harness.engine.startMode = .fails(TestError())
        var cleaned: [UUID] = []
        let coordinator = makePhotosCoordinator(harness: harness, cleanupPhotosStaging: {
            cleaned.append($0.importID)
            try? FileManager.default.removeItem(at: $0.stagingDirectoryURL)
        })
        let context = try makePhotosContext(destinationPath: "/tmp/photos-dest")

        await coordinator.startPreview(photosImportContext: context)
        _ = await waitForCondition { harness.runSessionStore.status == .failed }

        let cleared = await waitForCondition { coordinator.activePhotosImportContext == nil }
        XCTAssertTrue(cleared, "A failed preview invalidates the Photos context")
        XCTAssertEqual(cleaned, [context.importID])
    }

    // MARK: - Where a follow-up preview goes after a finished transfer (PR #321)

    @MainActor
    private final class RouteLog {
        var routes: [AppRoute] = []
    }

    @MainActor
    private func makeRoutingCoordinator(harness: AppStateHarness, routes: RouteLog) -> RunCoordinator {
        RunCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            runSessionStore: harness.runSessionStore,
            finderService: harness.finderService,
            showSettingsWindowAction: {},
            navigate: { routes.routes.append($0) },
            canStartRun: { true },
            cleanupPhotosStaging: { try? FileManager.default.removeItem(at: $0.stagingDirectoryURL) }
        )
    }

    /// Runs the coordinator's next transfer to completion against `source` and
    /// `destination`, then waits for the completion sink to record its origin.
    @MainActor
    private func finishTransfer(
        _ coordinator: RunCoordinator,
        harness: AppStateHarness,
        source: String,
        destination: String
    ) async {
        harness.engine.preflightResult = .success(RunPreflight(
            configuration: RunConfiguration(mode: .transfer, sourcePath: source, destinationPath: destination),
            resolvedSourcePath: source,
            resolvedDestinationPath: destination
        ))
        harness.engine.startMode = .events([
            .complete(RunSummary(
                status: .finished,
                title: "Transfer complete",
                metrics: RunMetrics(copiedCount: 1),
                artifacts: RunArtifactPaths(destinationRoot: destination)
            ))
        ])
        await coordinator.startTransfer()
        coordinator.confirmRunPrompt()
        _ = await waitForCondition { harness.runSessionStore.summary?.status == .finished }
        _ = await waitForCondition { coordinator.lastTransferOrigin != nil }
    }

    @MainActor
    private func allowFollowUpPreview(_ harness: AppStateHarness, destination: String) {
        harness.engine.startMode = .events([
            .complete(RunSummary(
                status: .dryRunFinished,
                title: "Preview complete",
                metrics: RunMetrics(plannedCount: 1),
                artifacts: RunArtifactPaths(destinationRoot: destination)
            ))
        ])
    }

    @MainActor
    func testFollowUpAfterWatchedTransferPreviewsTheWatchedSourceNotSetup() async {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/unrelated-setup-src"
        harness.setupStore.destinationPath = "/tmp/watched-dest"
        let routes = RouteLog()
        let coordinator = makeRoutingCoordinator(harness: harness, routes: routes)
        let context = makeWatchedContext(destinationPath: "/tmp/watched-dest")

        await coordinator.startPreview(importContext: context)
        _ = await waitForCondition { harness.runSessionStore.summary != nil }
        await finishTransfer(coordinator, harness: harness, source: "/tmp/watched-src", destination: "/tmp/watched-dest")
        XCTAssertEqual(coordinator.lastTransferOrigin, .watched(context))
        XCTAssertNil(coordinator.activeWatchedImportContext, "The finished transfer consumed the context")

        allowFollowUpPreview(harness, destination: "/tmp/watched-dest")
        let preflightsBefore = harness.engine.preflightConfigurations.count
        await coordinator.startPreviewOfLastTransferSource()
        _ = await waitForCondition { harness.runSessionStore.summary?.status == .dryRunFinished }

        XCTAssertEqual(harness.engine.preflightConfigurations.count, preflightsBefore + 1)
        let requested = harness.engine.preflightConfigurations.last
        XCTAssertEqual(requested?.mode, .preview)
        XCTAssertEqual(requested?.sourcePath, "/tmp/watched-src", "Not the unrelated folder Setup points at")
        XCTAssertEqual(requested?.destinationPath, "/tmp/watched-dest")
        XCTAssertNil(requested?.profileName)
        XCTAssertEqual(routes.routes.last, .organize(.run))
    }

    @MainActor
    func testFollowUpAfterPhotosTransferOpensPhotosAndStartsNoPreview() async throws {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/unrelated-setup-src"
        harness.setupStore.destinationPath = "/tmp/photos-dest"
        let routes = RouteLog()
        let coordinator = makeRoutingCoordinator(harness: harness, routes: routes)
        let context = try makePhotosContext(destinationPath: "/tmp/photos-dest")
        defer { try? FileManager.default.removeItem(at: context.stagingDirectoryURL) }

        await coordinator.startPreview(photosImportContext: context)
        _ = await waitForCondition { harness.runSessionStore.summary != nil }
        await finishTransfer(coordinator, harness: harness, source: context.stagingDirectoryURL.path, destination: "/tmp/photos-dest")
        XCTAssertEqual(coordinator.lastTransferOrigin, .photos)

        let preflightsBefore = harness.engine.preflightConfigurations.count
        routes.routes.removeAll()
        await coordinator.startPreviewOfLastTransferSource()

        XCTAssertEqual(routes.routes, [.photos])
        XCTAssertEqual(harness.engine.preflightConfigurations.count, preflightsBefore, "No Setup preview is substituted")
    }

    @MainActor
    func testFollowUpAfterSetupTransferPreviewsSetupWhileSetupIsUnchanged() async {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        let routes = RouteLog()
        let coordinator = makeRoutingCoordinator(harness: harness, routes: routes)

        await finishTransfer(coordinator, harness: harness, source: "/tmp/source", destination: "/tmp/destination")
        XCTAssertEqual(coordinator.lastTransferOrigin, .setup(sourcePath: "/tmp/source", destinationPath: "/tmp/destination"))

        allowFollowUpPreview(harness, destination: "/tmp/destination")
        let preflightsBefore = harness.engine.preflightConfigurations.count
        await coordinator.startPreviewOfLastTransferSource()
        _ = await waitForCondition { harness.runSessionStore.summary?.status == .dryRunFinished }

        XCTAssertEqual(harness.engine.preflightConfigurations.count, preflightsBefore + 1)
        XCTAssertEqual(harness.engine.preflightConfigurations.last?.mode, .preview)
        XCTAssertEqual(harness.engine.preflightConfigurations.last?.sourcePath, "/tmp/source")
    }

    @MainActor
    func testFollowUpAfterSetupTransferStartsNothingOnceSetupHasChanged() async {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        let routes = RouteLog()
        let coordinator = makeRoutingCoordinator(harness: harness, routes: routes)
        await finishTransfer(coordinator, harness: harness, source: "/tmp/source", destination: "/tmp/destination")

        harness.setupStore.sourcePath = "/tmp/a-different-folder"
        let preflightsBefore = harness.engine.preflightConfigurations.count
        routes.routes.removeAll()
        await coordinator.startPreviewOfLastTransferSource()

        XCTAssertEqual(harness.engine.preflightConfigurations.count, preflightsBefore)
        XCTAssertTrue(routes.routes.isEmpty)

        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/a-different-destination"
        await coordinator.startPreviewOfLastTransferSource()
        XCTAssertEqual(harness.engine.preflightConfigurations.count, preflightsBefore, "A changed destination also blocks it")
    }

    @MainActor
    func testFollowUpWithNoFinishedTransferStartsNothing() async {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        let routes = RouteLog()
        let coordinator = makeRoutingCoordinator(harness: harness, routes: routes)

        await coordinator.startPreviewOfLastTransferSource()

        XCTAssertTrue(harness.engine.preflightConfigurations.isEmpty)
        XCTAssertTrue(routes.routes.isEmpty)
    }

    @MainActor
    func testStartingANewRunForgetsTheLastTransferOrigin() async {
        let harness = AppStateHarness()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        let coordinator = makeRoutingCoordinator(harness: harness, routes: RouteLog())
        await finishTransfer(coordinator, harness: harness, source: "/tmp/source", destination: "/tmp/destination")
        XCTAssertNotNil(coordinator.lastTransferOrigin)

        allowFollowUpPreview(harness, destination: "/tmp/destination")
        await coordinator.startPreview()

        XCTAssertNil(coordinator.lastTransferOrigin)
    }

    // CF-54a: Starting a new Photos import preview while a previous unconsumed
    // Photos import preview is active must clean up the prior staging directory.
    @MainActor
    func testStartPreviewPhotosImportDiscardsPriorUnconsumedStagingDirectory() async throws {
        let harness = AppStateHarness()
        let coordinator = makeRoutingCoordinator(harness: harness, routes: RouteLog())

        let first = try makePhotosContext(destinationPath: "/tmp/photos-dest")
        let second = try makePhotosContext(destinationPath: "/tmp/photos-dest")
        defer {
            try? FileManager.default.removeItem(at: first.stagingDirectoryURL)
            try? FileManager.default.removeItem(at: second.stagingDirectoryURL)
        }

        allowFollowUpPreview(harness, destination: "/tmp/photos-dest")
        await coordinator.startPreview(photosImportContext: first)
        let firstReady = await waitForCondition { harness.runSessionStore.status == .dryRunFinished }
        XCTAssertTrue(firstReady)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.stagingDirectoryURL.path))

        allowFollowUpPreview(harness, destination: "/tmp/photos-dest")
        await coordinator.startPreview(photosImportContext: second)
        let secondReady = await waitForCondition { harness.runSessionStore.status == .dryRunFinished }
        XCTAssertTrue(secondReady)

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: first.stagingDirectoryURL.path),
            "Prior unconsumed Photos staging directory must be cleaned up when replaced"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: second.stagingDirectoryURL.path),
            "New Photos staging directory must stay intact"
        )

        // Negative: re-previewing the exact same PhotosImportContext must NOT
        // delete its own staging directory.
        allowFollowUpPreview(harness, destination: "/tmp/photos-dest")
        await coordinator.startPreview(photosImportContext: second)
        let thirdReady = await waitForCondition { harness.runSessionStore.status == .dryRunFinished }
        XCTAssertTrue(thirdReady)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: second.stagingDirectoryURL.path),
            "Re-previewing the same PhotosImportContext must keep its staging directory"
        )
    }
}
