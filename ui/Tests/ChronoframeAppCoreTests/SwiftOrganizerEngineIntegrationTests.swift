import Darwin
import Foundation
import XCTest
@testable import ChronoframeAppCore

final class SwiftOrganizerEngineIntegrationTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftOrganizerEngineIntegrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    @MainActor
    func testPreflightResolvesProfileAndCountsPendingJobs() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let database = try OrganizerDatabase(url: destinationURL.appendingPathComponent(".organize_cache.db"))
        try database.enqueueJobs([
            CopyJobRecord(
                sourcePath: "/tmp/a.jpg",
                destinationPath: "/tmp/b.jpg",
                identity: FileIdentity(size: 1, digest: "pending"),
                status: .pending
            )
        ])
        database.close()

        let repository = TestProfilesRepository(
            profiles: [
                Profile(name: "camera", sourcePath: sourceURL.path, destinationPath: destinationURL.path),
            ],
            profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
        )
        let engine = SwiftOrganizerEngine(authorizer: UnrestrictedTrialAuthorizer(), profilesRepository: repository)

        let preflight = try await engine.preflight(
            RunConfiguration(
                mode: .preview,
                profileName: "camera",
                folderStructure: .yyyyMonEvent
            )
        )

        XCTAssertEqual(preflight.resolvedSourcePath, sourceURL.path)
        XCTAssertEqual(preflight.resolvedDestinationPath, destinationURL.path)
        XCTAssertEqual(preflight.configuration.folderStructure, .yyyyMonEvent)
        XCTAssertEqual(preflight.pendingJobCount, 1)
        XCTAssertEqual(preflight.profilesFilePath, repository.profilesFileURL().path)
    }

    @MainActor
    func testStartPreviewStreamsPlannerEventsAndWritesArtifacts() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let fileURL = sourceURL.appendingPathComponent("camera/IMG_20240102_101010.jpg")
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("alpha".utf8).write(to: fileURL)

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )

        let stream = try engine.start(
            RunConfiguration(
                mode: .preview,
                sourcePath: sourceURL.path,
                destinationPath: destinationURL.path
            )
        )
        let events = try await Self.collect(stream)

        // Discovery, destination indexing, and source hashing are streamed live
        // from the planner so the Run workspace can show determinate progress.
        XCTAssertEqual(Self.render(events), [
            "startup",
            "phaseStarted:discovery",
            "phaseCompleted:discovery",
            "phaseStarted:dest_hash",
            "phaseCompleted:dest_hash",
            "phaseStarted:src_hash",
            "phaseProgress:src_hash:1/1",
            "phaseCompleted:src_hash",
            "phaseStarted:classification",
            "phaseCompleted:classification",
            "dateHistogram:1",
            "copyPlanReady:1",
            "complete:dryRunFinished",
        ])

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected complete event")
        }

        XCTAssertEqual(summary.metrics.discoveredCount, 1)
        XCTAssertEqual(summary.metrics.plannedCount, 1)
        XCTAssertEqual(summary.metrics.dateHistogram.map(\.key), ["2024-01"])
        XCTAssertEqual(summary.metrics.dateHistogram.map(\.plannedCount), [1])
        XCTAssertEqual(summary.status, .dryRunFinished)
        XCTAssertEqual(summary.title, "Preview complete")
        XCTAssertEqual(summary.artifacts.destinationRoot, destinationURL.path)

        guard let reportPath = summary.artifacts.reportPath else {
            return XCTFail("Missing report path")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: reportPath))
        let reportContents = try String(contentsOfFile: reportPath, encoding: .utf8)
        XCTAssertTrue(reportContents.contains("Source,Destination,Hash,Status"))
        XCTAssertTrue(reportContents.contains(fileURL.path))
        XCTAssertTrue(reportContents.contains("PENDING"))

        XCTAssertEqual(
            summary.artifacts.logsDirectoryPath,
            destinationURL.appendingPathComponent(".organize_logs", isDirectory: true).path
        )
        XCTAssertEqual(
            summary.artifacts.logFilePath,
            destinationURL.appendingPathComponent(".organize_log.txt").path
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: summary.artifacts.logFilePath ?? ""))
    }

    @MainActor
    func testStartPreviewRefusesDanglingSymlinkAtRunLogAndCreatesNothingThroughIt() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        try Data("alpha".utf8).write(to: sourceURL.appendingPathComponent("IMG_20240102_101010.jpg"))

        // A dangling link reads as "missing" to fileExists, so a create-if-absent
        // write would materialize a file at the link's target.
        let plantedTarget = temporaryDirectoryURL.appendingPathComponent("planted-target.txt")
        try FileManager.default.createSymbolicLink(
            at: destinationURL.appendingPathComponent(".organize_log.txt"),
            withDestinationURL: plantedTarget
        )

        let stream = try makeEngine().start(
            RunConfiguration(mode: .preview, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
        )

        do {
            _ = try await Self.collect(stream)
            XCTFail("Preview must refuse a link where the run log belongs")
        } catch {
            XCTAssertEqual(
                error as? DestinationMetadataUnsafeError,
                DestinationMetadataUnsafeError(itemName: ".organize_log.txt")
            )
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: plantedTarget.path))
    }

    @MainActor
    func testStartPreviewSurfacesCrowdedGreenfieldDayAsInfo() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("crowded-source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("crowded-dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        for index in 1...1_001 {
            let fileURL = sourceURL.appendingPathComponent(
                String(format: "batch/IMG_20260419_%06d.jpg", index)
            )
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("source-\(index)".utf8).write(to: fileURL)
        }

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )

        let stream = try engine.start(
            RunConfiguration(
                mode: .preview,
                sourcePath: sourceURL.path,
                destinationPath: destinationURL.path
            )
        )
        let events = try await Self.collect(stream)

        let issues = events.compactMap { event -> RunIssue? in
            if case let .issue(issue) = event {
                return issue
            }
            return nil
        }
        XCTAssertTrue(issues.contains {
            $0.severity == .info
                && $0.message == "Day 2026-04-19: 1,001 files — using 4-digit sequence numbers."
        })
        XCTAssertFalse(issues.contains {
            $0.severity == .warning && $0.message.contains("Sequence overflow")
        })
        XCTAssertTrue(events.contains {
            if case let .dateHistogram(buckets) = $0 {
                return buckets.map(\.key) == ["2026-04"]
                    && buckets.map(\.plannedCount) == [1_001]
            }
            return false
        })

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected complete event")
        }
        XCTAssertEqual(summary.metrics.dateHistogram.map(\.key), ["2026-04"])
        XCTAssertEqual(summary.metrics.dateHistogram.map(\.plannedCount), [1_001])
    }

    @MainActor
    func testStartTransferExecutesNativeCopyAndWritesExecutionArtifacts() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let fileURL = sourceURL.appendingPathComponent("camera/IMG_20240102_101010.jpg")
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("alpha".utf8).write(to: fileURL)

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )

        let stream = try engine.start(
            RunConfiguration(
                mode: .transfer,
                sourcePath: sourceURL.path,
                destinationPath: destinationURL.path
            )
        )
        let events = try await Self.collect(stream)

        XCTAssertEqual(Self.render(events), [
            "startup",
            "phaseStarted:discovery",
            "phaseCompleted:discovery",
            "phaseStarted:dest_hash",
            "phaseCompleted:dest_hash",
            "phaseStarted:src_hash",
            "phaseProgress:src_hash:1/1",
            "phaseCompleted:src_hash",
            "phaseStarted:classification",
            "phaseCompleted:classification",
            "dateHistogram:1",
            "copyPlanReady:1",
            "phaseStarted:copy",
            "phaseProgress:copy:1/1",
            "phaseCompleted:copy",
            "complete:finished",
        ])

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected completion summary")
        }

        XCTAssertEqual(summary.status, .finished)
        XCTAssertEqual(summary.title, "Done")
        XCTAssertEqual(summary.metrics.discoveredCount, 1)
        XCTAssertEqual(summary.metrics.plannedCount, 1)
        XCTAssertEqual(summary.metrics.copiedCount, 1)
        XCTAssertEqual(summary.metrics.failedCount, 0)
        XCTAssertEqual(summary.metrics.dateHistogram.map(\.key), ["2024-01"])
        XCTAssertEqual(summary.metrics.dateHistogram.map(\.plannedCount), [1])

        let copiedFileURL = destinationURL.appendingPathComponent("2024/01/02/2024-01-02_001.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedFileURL.path))

        let copiedJobCount = try Self.withDatabaseWhenReady(at: destinationURL.appendingPathComponent(".organize_cache.db")) { database in
            try database.loadQueuedJobs(status: .copied).count
        }
        XCTAssertEqual(copiedJobCount, 1)

        let destinationCachePaths = try Self.withDatabaseWhenReady(
            at: destinationURL.appendingPathComponent(".organize_cache.db")
        ) { database in
            try database.loadRawCacheRecords(namespace: .destination).map(\.path)
        }
        XCTAssertEqual(destinationCachePaths, [copiedFileURL.path])

        let logsDirectoryPath = try XCTUnwrap(summary.artifacts.logsDirectoryPath)
        let logsDirectoryURL = URL(fileURLWithPath: logsDirectoryPath, isDirectory: true)
        let receipts = try FileManager.default.contentsOfDirectory(at: logsDirectoryURL, includingPropertiesForKeys: nil)
        XCTAssertEqual(receipts.filter { $0.lastPathComponent.hasPrefix("audit_receipt_") }.count, 1)

        let logContents = try String(
            contentsOfFile: try XCTUnwrap(summary.artifacts.logFilePath),
            encoding: .utf8
        )
        XCTAssertTrue(logContents.contains("Run complete"))
    }

    /// Finding #4: a source that cannot be hashed yields zero planned copies.
    /// That is not "Already up to date" — files are missing from the
    /// destination, so the run must complete as `.failed`.
    @MainActor
    func testTransferWithOnlyUnreadableSourceReportsFailedNotUpToDate() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let fileURL = sourceURL.appendingPathComponent("camera/IMG_20240102_101010.jpg")
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("unreadable".utf8).write(to: fileURL)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o000)], ofItemAtPath: fileURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: fileURL.path) }

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )
        let stream = try engine.start(
            RunConfiguration(mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
        )
        let events = try await Self.collect(stream)

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected completion summary")
        }
        XCTAssertEqual(summary.status, .failed)
        XCTAssertEqual(summary.title, "Some files couldn't be read")
        XCTAssertEqual(summary.metrics.hashErrorCount, 1)
        XCTAssertEqual(summary.metrics.copiedCount, 0)
    }

    /// Finding #4: a run that copies some files but leaves others unprocessed
    /// (here an unreadable source) is incomplete, not "Done" — even though it
    /// never hit the abort threshold. The readable file is still copied.
    @MainActor
    func testTransferWithMixedSourcesCopiesGoodFileButReportsIncomplete() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let goodURL = sourceURL.appendingPathComponent("camera/IMG_20240102_101010.jpg")
        let badURL = sourceURL.appendingPathComponent("camera/IMG_20240103_101010.jpg")
        try FileManager.default.createDirectory(at: goodURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("good".utf8).write(to: goodURL)
        try Data("bad".utf8).write(to: badURL)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o000)], ofItemAtPath: badURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: badURL.path) }

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )
        let stream = try engine.start(
            RunConfiguration(mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
        )
        let events = try await Self.collect(stream)

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected completion summary")
        }
        XCTAssertEqual(summary.status, .failed)
        XCTAssertEqual(summary.title, "Transfer incomplete")
        XCTAssertEqual(summary.metrics.copiedCount, 1)
        XCTAssertEqual(summary.metrics.hashErrorCount, 1)
        // The readable file was still organized.
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destinationURL.appendingPathComponent("2024/01/02/2024-01-02_001.jpg").path
        ))
    }

    /// A confirmed batch file whose content changes before the execution
    /// re-plan drops out of `FreeTestBatchSelection.apply` — its identity no
    /// longer matches what was confirmed — so it is never copied, even
    /// though it was part of the batch offered and accepted. The completion
    /// summary's `copiedBatchSourcePaths` must reflect only the file that
    /// was actually retained and copied, not the full confirmed selection,
    /// or a consumer keying off it (the watched-source checkpoint) would
    /// acknowledge a file this run never touched.
    @MainActor
    func testBatchDropsAConfirmedFileWhoseIdentityChangedBeforeTheReplan() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        // MediaDiscovery reports the kernel-canonical path (e.g. /var/folders/...
        // resolves through the /private firmlink on macOS, which
        // `resolvingSymlinksInPath()` does not follow). Confirming the batch
        // against the literal, non-canonical path would make
        // FreeTestBatchSelection.apply fail to match anything, which is not
        // what this test is about.
        let resolvedSourceURL = URL(fileURLWithPath: Self.canonicalPath(sourceURL), isDirectory: true)
        let aURL = resolvedSourceURL.appendingPathComponent("camera/IMG_20240102_101010.jpg")
        let bURL = resolvedSourceURL.appendingPathComponent("camera/IMG_20240103_101010.jpg")
        try FileManager.default.createDirectory(at: aURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("alpha".utf8).write(to: aURL)
        try Data("beta-original".utf8).write(to: bURL)

        // Confirm the batch against the files as they stood at confirmation time.
        let hasher = FileIdentityHasher()
        let confirmedIdentities: [String: FileIdentity] = [
            aURL.path: try hasher.hashIdentity(at: aURL),
            bURL.path: try hasher.hashIdentity(at: bURL),
        ]
        let batch = FreeTestBatchSelection(confirmedIdentities: confirmedIdentities)

        // b.jpg changes in place after confirmation, before the run's re-plan.
        try Data("beta-edited".utf8).write(to: bURL)

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )
        let stream = try engine.start(
            RunConfiguration(mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path),
            batch: batch
        )
        let events = try await Self.collect(stream)

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected completion summary")
        }
        XCTAssertEqual(summary.status, .finished)
        XCTAssertEqual(summary.metrics.copiedCount, 1)
        XCTAssertEqual(
            summary.copiedBatchSourcePaths, [aURL.path],
            "b.jpg was confirmed but changed before the re-plan, so it must not be reported as retained"
        )

        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destinationURL.appendingPathComponent("2024/01/02/2024-01-02_001.jpg").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: destinationURL.appendingPathComponent("2024/01/03/2024-01-03_001.jpg").path
        ), "The changed file was never copied")

        // The shortfall is surfaced, not silently absorbed.
        let shortfallIssues = events.compactMap { event -> RunIssue? in
            if case let .issue(issue) = event { return issue }
            return nil
        }
        XCTAssertTrue(
            shortfallIssues.contains { $0.message.contains("1 file of the 2 you confirmed") },
            "A shrunk batch must say so"
        )
    }

    /// An unreadable file *outside* the batch still fails the whole run
    /// (`hashErrorCount` is computed from the full discovered set, not the
    /// reduced batch), even though every batch file copied cleanly. The
    /// completion summary must not report `copiedBatchSourcePaths` for a run
    /// that finished `.failed` — a consumer that keyed acknowledgment off
    /// "retained" paths without checking status would otherwise treat a
    /// failed run as if the batch had succeeded.
    @MainActor
    func testBatchReportsNoRetainedPathsWhenAnUnrelatedFileFailsToHash() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        // MediaDiscovery reports the kernel-canonical path (e.g. /var/folders/...
        // resolves through the /private firmlink on macOS, which
        // `resolvingSymlinksInPath()` does not follow). Confirming the batch
        // against the literal, non-canonical path would make
        // FreeTestBatchSelection.apply fail to match anything, which is not
        // what this test is about.
        let resolvedSourceURL = URL(fileURLWithPath: Self.canonicalPath(sourceURL), isDirectory: true)
        let goodURL = resolvedSourceURL.appendingPathComponent("camera/IMG_20240102_101010.jpg")
        let badURL = resolvedSourceURL.appendingPathComponent("camera/IMG_20240103_101010.jpg")
        try FileManager.default.createDirectory(at: goodURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("good".utf8).write(to: goodURL)
        try Data("bad".utf8).write(to: badURL)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o000)], ofItemAtPath: badURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: badURL.path) }

        // The batch confirms only the good, readable file.
        let hasher = FileIdentityHasher()
        let batch = FreeTestBatchSelection(confirmedIdentities: [
            goodURL.path: try hasher.hashIdentity(at: goodURL),
        ])

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )
        let stream = try engine.start(
            RunConfiguration(mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path),
            batch: batch
        )
        let events = try await Self.collect(stream)

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected completion summary")
        }
        XCTAssertEqual(summary.status, .failed, "The unrelated hash error still fails the run")
        XCTAssertEqual(summary.metrics.copiedCount, 1, "The confirmed file was still copied")
        XCTAssertNil(
            summary.copiedBatchSourcePaths,
            "A failed run must not report retained batch paths, even though the batch file itself copied"
        )
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destinationURL.appendingPathComponent("2024/01/02/2024-01-02_001.jpg").path
        ), "The batch file was copied even though the overall run is reported as failed")
    }

    /// Finding #3: a parallel transfer paused on permanently-low disk must
    /// observe `cancelCurrentRun()` and stop. The copy workers run on GCD
    /// queues where `Task.isCancelled` is always false, so before the shared
    /// cancellation flag was plumbed into the transfer stream a cancel never
    /// reached them and the run hung in `group.wait()` while files could still
    /// be written once space returned. With the fix the stream finishes
    /// promptly and nothing is copied.
    @MainActor
    func testParallelTransferObservesCancellationWhilePausedOnLowDisk() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        // Two distinct files → two parallel copy jobs (not internal duplicates).
        for index in 0..<2 {
            let day = String(format: "%02d", index + 2) // 02, 03 — valid dates
            let fileURL = sourceURL.appendingPathComponent("camera/IMG_202401\(day)_101010.jpg")
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("payload-\(index)-\(String(repeating: "x", count: index + 1))".utf8).write(to: fileURL)
        }

        // Permanent low disk forces every copy worker to park in
        // `checkDiskSpace`; pin power/thermal so concurrency isn't throttled to 1.
        var executor = TransferExecutor()
        executor.freeDiskSpaceProvider = { _ in 0 }
        executor.isLowPowerModeEnabledProvider = { false }
        executor.thermalStateProvider = { .nominal }

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            ),
            transferExecutor: executor
        )

        let stream = try engine.start(
            RunConfiguration(
                mode: .transfer,
                sourcePath: sourceURL.path,
                destinationPath: destinationURL.path,
                verifyCopies: false,
                parallelTransferEnabled: true,
                workerCount: 2
            )
        )

        // Consume events; the moment a worker reports the low-disk pause, cancel.
        // If cancellation did not propagate to the GCD workers this loop would
        // never terminate (the run stays parked), so reaching the end of the
        // stream is itself the assertion that the fix works.
        var sawPause = false
        for try await event in stream {
            if case let .issue(issue) = event,
               issue.message.contains("Paused: Insufficient disk space") {
                sawPause = true
                engine.cancelCurrentRun()
            }
        }

        XCTAssertTrue(sawPause, "Expected the low-disk pause to be reported before cancellation")

        // Nothing may be copied into the destination after cancellation.
        let copiedMedia = FileManager.default
            .enumerator(at: destinationURL, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension.lowercased() == "jpg" } ?? []
        XCTAssertTrue(copiedMedia.isEmpty, "No media may be written after the run was cancelled: \(copiedMedia)")
    }

    @MainActor
    func testCancelAfterReceiptCompletionStillReportsFinishedTransfer() async throws {
        let source = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destination = temporaryDirectoryURL.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let original = source.appendingPathComponent("IMG_20240101_101010.jpg")
        let bytes = Data("original".utf8)
        try bytes.write(to: original)
        let authorizer = SlowAuthorizer()
        let engine = SwiftOrganizerEngine(authorizer: authorizer, profilesRepository: TestProfilesRepository(profiles: [], profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")))
        // This callback occurs after all copies and the COMPLETED receipt landed,
        // but before the terminal event reaches the UI.
        authorizer.whileFinalizing = { [weak engine] in await engine?.cancelCurrentRun() }
        let stream = try engine.start(RunConfiguration(mode: .transfer, sourcePath: source.path, destinationPath: destination.path, verifyCopies: true))
        var finalSummary: RunSummary?
        for try await event in stream {
            if case let .complete(summary) = event { finalSummary = summary }
        }
        let summary = try XCTUnwrap(finalSummary)
        XCTAssertEqual(summary.status, .finished)
        XCTAssertEqual(summary.metrics.copiedCount, 1)
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        let logsPath = try XCTUnwrap(summary.artifacts.logsDirectoryPath)
        let receipts = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: logsPath), includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("audit_receipt_") && $0.pathExtension == "json" }
        XCTAssertEqual(receipts.count, 1)
        let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: try XCTUnwrap(receipts.first))) as? [String: Any])
        XCTAssertEqual(receipt["status"] as? String, "COMPLETED")
    }

    @MainActor
    func testCancelledFreshAndResumedTransferEmitReceiptBackedFinalCounts() async throws {
        let source = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destination = temporaryDirectoryURL.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        var originals: [URL: Data] = [:]
        for index in 1...20 {
            let day = String(format: "%02d", index)
            let url = source.appendingPathComponent("IMG_202401\(day)_101010.jpg")
            let bytes = Data("original-\(index)".utf8)
            try bytes.write(to: url)
            originals[url] = bytes
        }
        // Let one real verified copy land, then keep disk space unavailable.
        // The remaining workers cannot race to completion before cancellation.
        var executor = TransferExecutor()
        executor.freeDiskSpaceProvider = { _ in
            let copies = FileManager.default.enumerator(at: destination, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "jpg" } ?? []
            return copies.isEmpty ? Int64.max : 0
        }
        let engine = SwiftOrganizerEngine(authorizer: UnrestrictedTrialAuthorizer(), profilesRepository: TestProfilesRepository(profiles: [], profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")), transferExecutor: executor)
        let configuration = RunConfiguration(mode: .transfer, sourcePath: source.path, destinationPath: destination.path, verifyCopies: true, parallelTransferEnabled: false)
        var seenReceipts = Set<URL>()
        for resume in [false, true] {
            let stream = try resume ? engine.resume(configuration) : engine.start(configuration)
            var finalSummary: RunSummary?
            var sawPause = false
            for try await event in stream {
                if case let .issue(issue) = event, issue.message.contains("Paused: Insufficient disk space"), !sawPause {
                    sawPause = true
                    engine.cancelCurrentRun()
                }
                if case let .complete(summary) = event { finalSummary = summary }
            }
            XCTAssertTrue(sawPause)
            let summary = try XCTUnwrap(finalSummary, "Cancellation must emit a terminal result after receipt finalization")
            XCTAssertEqual(summary.status, .cancelled)
            XCTAssertEqual(summary.metrics.copiedCount, resume ? 0 : 1)
            if resume {
                XCTAssertGreaterThan(summary.metrics.plannedCount, 0)
                XCTAssertLessThan(summary.metrics.plannedCount, originals.count)
            } else {
                XCTAssertEqual(summary.metrics.plannedCount, originals.count)
            }
            let logsPath = try XCTUnwrap(summary.artifacts.logsDirectoryPath)
            let receipts = Set(try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: logsPath), includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("audit_receipt_") && $0.pathExtension == "json" })
            let newReceipts = receipts.subtracting(seenReceipts)
            XCTAssertEqual(newReceipts.count, 1)
            let receiptURL = try XCTUnwrap(newReceipts.first)
            seenReceipts = receipts
            let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
            XCTAssertEqual(receipt["status"] as? String, "ABORTED")
            let transfers = try XCTUnwrap(receipt["transfers"] as? [[String: Any]])
            XCTAssertEqual(transfers.count, summary.metrics.copiedCount)
            for transfer in transfers {
                let src = try XCTUnwrap(transfer["source"] as? String)
                let dst = try XCTUnwrap(transfer["dest"] as? String)
                XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: src)), try Data(contentsOf: URL(fileURLWithPath: dst)))
            }
        }
        for (url, bytes) in originals { XCTAssertEqual(try Data(contentsOf: url), bytes) }
        var pendingCount: Int?
        let queueReadable = await waitForCondition {
            guard let database = try? OrganizerDatabase(url: destination.appendingPathComponent(".organize_cache.db"), readOnly: true) else { return false }
            defer { database.close() }
            pendingCount = try? database.pendingJobCount()
            return pendingCount != nil
        }
        XCTAssertTrue(queueReadable)
        XCTAssertGreaterThan(try XCTUnwrap(pendingCount), 0)
        XCTAssertLessThan(try XCTUnwrap(pendingCount), originals.count)
    }

    @MainActor
    func testResumeTransferUsesPersistedRawQueueAndEmitsCopyOnlyEvents() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let fileURL = sourceURL.appendingPathComponent("incoming/photo.jpg")
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("resume-data".utf8).write(to: fileURL)
        let identity = try FileIdentityHasher().hashIdentity(at: fileURL)

        let database = try OrganizerDatabase(url: destinationURL.appendingPathComponent(".organize_cache.db"))
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: fileURL.path,
                destinationPath: destinationURL.appendingPathComponent("2023/06/15/2023-06-15_001.jpg").path,
                hash: identity.rawValue,
                status: .pending
            ),
        ])
        database.close()

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )

        let stream = try engine.resume(
            RunConfiguration(
                mode: .transfer,
                sourcePath: sourceURL.path,
                destinationPath: destinationURL.path
            )
        )
        let events = try await Self.collect(stream)

        XCTAssertEqual(Self.render(events), [
            "startup",
            "copyPlanReady:1",
            "dateHistogram:1",
            "phaseStarted:copy",
            "phaseProgress:copy:1/1",
            "phaseCompleted:copy",
            "complete:finished",
        ])

        let histogramBuckets = events.compactMap { event -> [DateHistogramBucket]? in
            if case let .dateHistogram(buckets) = event { return buckets }
            return nil
        }
        XCTAssertEqual(
            histogramBuckets,
            [[DateHistogramBucket(key: "2023-06", plannedCount: 1)]],
            "Resume must reconstruct the source-timeline histogram from the persisted queue so the Run screen's Timeline panel renders bars instead of the empty 'Scanning source' state."
        )

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected completion summary")
        }

        XCTAssertEqual(summary.status, .finished)
        XCTAssertEqual(summary.metrics.plannedCount, 1)
        XCTAssertEqual(summary.metrics.copiedCount, 1)
        XCTAssertEqual(summary.metrics.failedCount, 0)
        XCTAssertEqual(summary.metrics.dateHistogram, [DateHistogramBucket(key: "2023-06", plannedCount: 1)])

        let resumedFileURL = destinationURL.appendingPathComponent("2023/06/15/2023-06-15_001.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: resumedFileURL.path))

        let resumedStatuses = try Self.withDatabaseWhenReady(at: destinationURL.appendingPathComponent(".organize_cache.db")) { database in
            try database.loadQueuedJobs().map(\.status)
        }
        XCTAssertEqual(resumedStatuses, [.copied])

        let resumedHashes = try Self.withDatabaseWhenReady(at: destinationURL.appendingPathComponent(".organize_cache.db")) { database in
            try database.loadRawCacheRecords(namespace: .destination).map(\.hash)
        }
        XCTAssertEqual(resumedHashes, [identity.rawValue])

        let logContents = try String(
            contentsOfFile: try XCTUnwrap(summary.artifacts.logFilePath),
            encoding: .utf8
        )
        XCTAssertTrue(logContents.contains("Found 1 pending jobs from interrupted session"))
        XCTAssertTrue(logContents.contains("Resumed session complete"))
    }

    // MARK: - Trial gate (free-trial step 4, T8)

    /// An engine for a resolved, locked customer, metered against `ledger`.
    ///
    /// The production authorizer rather than a stub, so these tests exercise the
    /// actual policy — including which refusal a locked customer gets — instead
    /// of a hand-written approximation of it.
    @MainActor
    private func meteredEngine(ledger: any TrialLedger) -> SwiftOrganizerEngine {
        SwiftOrganizerEngine(
            authorizer: EntitlementTrialAuthorizer(ledger: ledger) {
                TrialEntitlementSnapshot(state: .locked, accountKey: Self.testAccountKey)
            },
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )
    }

    private static let testAccountKey = "app-txn-1"

    /// The T8 acceptance criterion: a refused transfer leaves no queued rows, no
    /// receipt, no spool journal, and no media.
    ///
    /// Deliberately NOT a whole-destination byte-identity assertion — planning
    /// legitimately writes `.organize_cache.db` and the run log before the gate
    /// is reached, and asserting otherwise would make the test a lie about what
    /// "nothing happened" means here.
    @MainActor
    func testRefusedTransferEnqueuesNothingWritesNoReceiptAndCopiesNothing() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        // Two distinct files on distinct days, so the plan is two transfers and
        // neither is an internal duplicate of the other.
        for day in ["02", "03"] {
            let fileURL = sourceURL.appendingPathComponent("camera/IMG_202401\(day)_101010.jpg")
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("payload-\(day)".utf8).write(to: fileURL)
        }
        let sourceDigests = try Self.mediaDigests(under: sourceURL)

        // One file of allowance against a two-file plan.
        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 1, dedupeFiles: 1))
        let engine = meteredEngine(ledger: ledger)

        let stream = try engine.start(
            RunConfiguration(mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
        )

        do {
            _ = try await Self.collect(stream)
            XCTFail("A refused transfer must not run to completion")
        } catch let error as TrialAuthorizationError {
            guard case let .allowanceSpent(refusal) = error.refusal else {
                return XCTFail("A resolved locked customer is told the allowance is spent, got \(error.refusal)")
            }
            XCTAssertEqual(refusal.meter, .organize)
            XCTAssertEqual(refusal.requested, 2)
            XCTAssertEqual(refusal.remaining, 1)
        }

        let queuedJobs = try Self.withDatabaseWhenReady(
            at: destinationURL.appendingPathComponent(".organize_cache.db")
        ) { try $0.loadQueuedJobs() }
        XCTAssertTrue(queuedJobs.isEmpty, "A refused transfer must enqueue nothing, got \(queuedJobs)")

        let logsContents = (try? FileManager.default.contentsOfDirectory(
            at: destinationURL.appendingPathComponent(".organize_logs", isDirectory: true),
            includingPropertiesForKeys: nil
        )) ?? []
        XCTAssertTrue(
            logsContents.filter { $0.lastPathComponent.hasPrefix("audit_receipt_") }.isEmpty,
            "A refused transfer must write no receipt, got \(logsContents)"
        )
        XCTAssertTrue(
            logsContents.filter { $0.pathExtension == "spool" }.isEmpty,
            "A refused transfer must write no spool journal, got \(logsContents)"
        )

        XCTAssertTrue(
            Self.mediaURLs(under: destinationURL).isEmpty,
            "A refused transfer must copy no media"
        )
        XCTAssertEqual(
            try Self.mediaDigests(under: sourceURL),
            sourceDigests,
            "A refused transfer must leave every source file exactly as it found it"
        )

        // A refusal writes nothing to the ledger either, so retrying after an
        // unlock starts from the same balance.
        XCTAssertEqual(try ledger.balance(accountKey: Self.testAccountKey).usage.organizeUsed, 0)
        XCTAssertTrue(try ledger.openReservations().isEmpty)
    }

    /// A run that is permitted charges the files that actually landed, and
    /// leaves no reservation open behind it.
    @MainActor
    func testCompletedTransferSettlesItsReservation() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let fileURL = sourceURL.appendingPathComponent("camera/IMG_20240102_101010.jpg")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("alpha".utf8).write(to: fileURL)

        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 10, dedupeFiles: 10))
        let engine = meteredEngine(ledger: ledger)

        let stream = try engine.start(
            RunConfiguration(mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
        )
        let events = try await Self.collect(stream)

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected completion summary")
        }
        XCTAssertEqual(summary.status, .finished)
        XCTAssertEqual(summary.metrics.copiedCount, 1)

        XCTAssertEqual(try ledger.balance(accountKey: Self.testAccountKey).usage.organizeUsed, 1)
        XCTAssertTrue(
            try ledger.openReservations().isEmpty,
            "A finished run must not leave its reservation open — an open reservation stays charged in full"
        )
    }

    /// Resuming an interrupted run must not charge for it twice, and must settle
    /// at the number of files that ended up in the destination — not at the
    /// larger number the original run reserved, and not at the size of the
    /// resumed batch alone.
    @MainActor
    func testResumeSettlesTheOriginalReservationWithoutChargingAgain() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let fileURL = sourceURL.appendingPathComponent("incoming/photo.jpg")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("resume-data".utf8).write(to: fileURL)
        let identity = try FileIdentityHasher().hashIdentity(at: fileURL)

        // The queue an interrupted run left behind: one file it already copied,
        // and one it never got to — both under the run's own ID.
        let interruptedRunID = UUID()
        let database = try OrganizerDatabase(url: destinationURL.appendingPathComponent(".organize_cache.db"))
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: "/already/copied.jpg",
                destinationPath: destinationURL.appendingPathComponent("2023/06/14/2023-06-14_001.jpg").path,
                hash: FileIdentity(size: 4, digest: "already-copied").rawValue,
                status: .copied,
                runID: interruptedRunID,
                mutationState: .finalized
            ),
            QueuedCopyJob(
                sourcePath: fileURL.path,
                destinationPath: destinationURL.appendingPathComponent("2023/06/15/2023-06-15_001.jpg").path,
                hash: identity.rawValue,
                status: .pending,
                runID: interruptedRunID
            ),
        ])
        database.close()

        // The reservation the interrupted run took up front, for the whole plan.
        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 10, dedupeFiles: 10))
        _ = try ledger.reserve(
            runID: interruptedRunID,
            accountKey: Self.testAccountKey,
            meter: .organize,
            count: 5,
            destinationRoot: destinationURL.path
        )
        XCTAssertEqual(
            try ledger.balance(accountKey: Self.testAccountKey).usage.organizeUsed, 5,
            "An open reservation is charged in full until it is settled"
        )

        let stream = try meteredEngine(ledger: ledger).resume(
            RunConfiguration(mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
        )
        let events = try await Self.collect(stream)

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected completion summary")
        }
        XCTAssertEqual(summary.status, .finished)
        XCTAssertEqual(summary.metrics.copiedCount, 1)

        // 2 — the file the interrupted run copied plus the one this pass copied.
        // Not 5 (the reservation, which the resume must settle rather than
        // leave standing), not 6 (a second reservation stacked on top of it),
        // and not 1 (the resumed batch alone, which would let the work the first
        // pass did go uncharged).
        XCTAssertEqual(
            try ledger.balance(accountKey: Self.testAccountKey).usage.organizeUsed, 2,
            "A resume settles the reservation it inherited, at the count the whole run landed"
        )
        XCTAssertTrue(try ledger.openReservations().isEmpty)
    }

    /// A queue that cannot be attributed to a reservation is metered, not waved
    /// through. Rows enqueued before run IDs existed carry none, so resuming
    /// them must not become a way to copy for free.
    @MainActor
    func testResumeOfAnUnattributableQueueIsRefusedWhenTheAllowanceIsSpent() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let fileURL = sourceURL.appendingPathComponent("incoming/photo.jpg")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("legacy-data".utf8).write(to: fileURL)
        let identity = try FileIdentityHasher().hashIdentity(at: fileURL)
        let resumedDestination = destinationURL.appendingPathComponent("2023/06/15/2023-06-15_001.jpg")

        let database = try OrganizerDatabase(url: destinationURL.appendingPathComponent(".organize_cache.db"))
        try database.enqueueQueuedJobs([
            // No run ID — the pre-T3 shape.
            QueuedCopyJob(
                sourcePath: fileURL.path,
                destinationPath: resumedDestination.path,
                hash: identity.rawValue,
                status: .pending
            ),
        ])
        database.close()

        // The whole allowance is already spent by an unrelated, settled run.
        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 1, dedupeFiles: 1))
        let spentRunID = UUID()
        _ = try ledger.reserve(
            runID: spentRunID, accountKey: Self.testAccountKey,
            meter: .organize, count: 1, destinationRoot: nil
        )
        try ledger.finalize(runID: spentRunID, actualCount: 1)

        let stream = try meteredEngine(ledger: ledger).resume(
            RunConfiguration(mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
        )

        do {
            _ = try await Self.collect(stream)
            XCTFail("A resume with no covering reservation must be metered like any other transfer")
        } catch let error as TrialAuthorizationError {
            guard case .allowanceSpent = error.refusal else {
                return XCTFail("Expected allowanceSpent, got \(error.refusal)")
            }
        }

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: resumedDestination.path),
            "A refused resume must copy nothing"
        )
        let statuses = try Self.withDatabaseWhenReady(
            at: destinationURL.appendingPathComponent(".organize_cache.db")
        ) { try $0.loadQueuedJobs().map(\.status) }
        XCTAssertEqual(statuses, [.pending], "The queue is left exactly as it was, so an unlock can resume it")
    }

    /// The gate is the only suspension point between the last cancellation
    /// check and the first mutation, and resolving entitlement can wait on the
    /// App Store — so a cancel can land inside it.
    ///
    /// Even with the UI holding the destination lease while stopping, no work
    /// should begin after cancellation. The reservation is given back because
    /// this is the one moment where nothing can have been mutated under it.
    @MainActor
    func testCancellingDuringAuthorizationEnqueuesNothingAndReleasesTheReservation() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let fileURL = sourceURL.appendingPathComponent("camera/IMG_20240102_101010.jpg")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("alpha".utf8).write(to: fileURL)

        let authorizer = SlowAuthorizer()
        let engine = SwiftOrganizerEngine(
            authorizer: authorizer,
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )
        // The cancel happens while the gate is suspended, which is exactly the
        // window a real StoreKit round-trip opens.
        authorizer.whileAuthorizing = { [weak engine] in
            await MainActor.run {
                guard let engine else { return }
                engine.cancelCurrentRun()
            }
        }

        let stream = try engine.start(
            RunConfiguration(mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
        )
        let events = try await Self.collect(stream)

        XCTAssertNil(
            events.last.flatMap { event -> RunSummary? in
                if case let .complete(summary) = event { return summary }
                return nil
            },
            "A run cancelled inside the gate finishes without a completion summary"
        )
        XCTAssertTrue(
            Self.mediaURLs(under: destinationURL).isEmpty,
            "Nothing may be copied after the lease was released"
        )

        let queuedJobs = try Self.withDatabaseWhenReady(
            at: destinationURL.appendingPathComponent(".organize_cache.db")
        ) { try $0.loadQueuedJobs() }
        XCTAssertTrue(queuedJobs.isEmpty, "Nothing may be enqueued after the lease was released, got \(queuedJobs)")

        XCTAssertEqual(
            authorizer.releasedRunIDs.count, 1,
            "The reservation is given back: nothing was enqueued, copied, or written under it"
        )
        XCTAssertEqual(authorizer.finalizedRunIDs, [], "Nothing landed, so nothing is settled")
    }

    // MARK: - Reorganize (free-trial step 4, T10)

    /// Reorganize requires the unlock outright. It is not metered — no
    /// reservation is taken, so there is nothing to settle and nothing to
    /// refund — and a locked customer is told they need the unlock rather than
    /// that their allowance is spent.
    @MainActor
    func testReorganizeRequiresTheUnlock() async throws {
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        for name in ["2024-04-08_001.HEIC", "2024-04-08_002.HEIC", "2024-04-09_001.HEIC"] {
            try Data("x".utf8).write(to: destinationURL.appendingPathComponent(name))
        }

        // A full allowance, to prove reorganize is gated on the unlock rather
        // than on the meter.
        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 500, dedupeFiles: 100))
        let engine = meteredEngine(ledger: ledger)
        let stream = try engine.reorganize(
            destinationRoot: destinationURL.path,
            targetStructure: .yyyyMMDD
        )

        do {
            _ = try await Self.collect(stream)
            XCTFail("A locked customer must not be able to reorganize")
        } catch let error as TrialAuthorizationError {
            XCTAssertEqual(
                error.refusal, .requiresUnlock,
                "Reorganize is unlock-only, so the refusal must never claim the allowance is spent"
            )
        }

        // Nothing moved: the flat files are still flat.
        for name in ["2024-04-08_001.HEIC", "2024-04-08_002.HEIC", "2024-04-09_001.HEIC"] {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: destinationURL.appendingPathComponent(name).path),
                "A refused reorganize must move nothing: \(name) was moved"
            )
        }
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: destinationURL.appendingPathComponent("2024/04/08/2024-04-08_001.HEIC").path
        ))

        let logs = (try? FileManager.default.contentsOfDirectory(
            at: destinationURL.appendingPathComponent(".organize_logs", isDirectory: true),
            includingPropertiesForKeys: nil
        )) ?? []
        XCTAssertTrue(
            logs.filter { $0.lastPathComponent.hasPrefix("reorganize_audit_receipt_") }.isEmpty,
            "A refused reorganize must write no receipt, got \(logs)"
        )

        // Unlock-only means unmetered: no reservation was taken either way.
        XCTAssertEqual(try ledger.balance(accountKey: Self.testAccountKey).usage.organizeUsed, 0)
        XCTAssertTrue(try ledger.openReservations().isEmpty)
    }

    /// An unlocked customer reorganizes normally, and still without a
    /// reservation — the unlock is the whole check.
    @MainActor
    func testReorganizeProceedsWhenUnlocked() async throws {
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        for name in ["2024-04-08_001.HEIC", "2024-04-09_001.HEIC"] {
            try Data("x".utf8).write(to: destinationURL.appendingPathComponent(name))
        }

        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 500, dedupeFiles: 100))
        let engine = SwiftOrganizerEngine(
            authorizer: EntitlementTrialAuthorizer(ledger: ledger) {
                TrialEntitlementSnapshot(
                    state: .unlocked(reason: .inAppPurchase),
                    accountKey: Self.testAccountKey
                )
            },
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )

        let stream = try engine.reorganize(
            destinationRoot: destinationURL.path,
            targetStructure: .yyyyMMDD
        )
        let events = try await Self.collect(stream)

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected completion summary")
        }
        XCTAssertEqual(summary.status, .reorganized)
        XCTAssertEqual(summary.metrics.movedCount, 2)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destinationURL.appendingPathComponent("2024/04/08/2024-04-08_001.HEIC").path
        ))
        XCTAssertEqual(try ledger.balance(accountKey: Self.testAccountKey).usage.organizeUsed, 0)
    }

    /// A layout that is already correct is reported as such for free. Refusing
    /// there would put a paywall in front of the word "no" — the same reason an
    /// empty organize run is permitted whatever the balance.
    @MainActor
    func testAlreadyCorrectLayoutIsReportedWithoutRequiringTheUnlock() async throws {
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let nestedURL = destinationURL.appendingPathComponent("2024/04/08", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedURL, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: nestedURL.appendingPathComponent("2024-04-08_001.HEIC"))

        let engine = meteredEngine(
            ledger: InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 500, dedupeFiles: 100))
        )
        let stream = try engine.reorganize(
            destinationRoot: destinationURL.path,
            targetStructure: .yyyyMMDD
        )
        let events = try await Self.collect(stream)

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected completion summary")
        }
        XCTAssertEqual(summary.status, .nothingToReorganize)
        XCTAssertEqual(summary.metrics.movedCount, 0)
    }

    /// An unrestricted authorizer is the CLI and Developer ID channel, and must
    /// behave exactly as it did before the gate existed.
    @MainActor
    func testUnrestrictedAuthorizerTransfersWithoutMetering() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        for day in ["02", "03", "04"] {
            let fileURL = sourceURL.appendingPathComponent("camera/IMG_202401\(day)_101010.jpg")
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("payload-\(day)".utf8).write(to: fileURL)
        }

        let stream = try makeEngine().start(
            RunConfiguration(mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
        )
        let events = try await Self.collect(stream)

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected completion summary")
        }
        XCTAssertEqual(summary.status, .finished)
        XCTAssertEqual(summary.metrics.copiedCount, 3)
    }

    // MARK: - Free whole month and the receipt path (FRX C-03, C-06)

    /// Two new files in March 2024 and one in February 2024.
    private func makeMonthSource() throws -> (source: URL, destination: URL) {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        for day in ["20240302", "20240303", "20240210"] {
            let fileURL = sourceURL.appendingPathComponent("camera/IMG_\(day)_101010.jpg")
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("month-payload-\(day)".utf8).write(to: fileURL)
        }
        return (sourceURL, destinationURL)
    }

    private func receiptURLs(in destinationURL: URL) -> [URL] {
        let logs = destinationURL.appendingPathComponent(".organize_logs", isDirectory: true)
        let contents = (try? FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil)) ?? []
        return contents.filter { $0.lastPathComponent.hasPrefix("audit_receipt_") }
    }

    @MainActor
    func testPreviewMetricsCarryNewFilesByMonth() async throws {
        let (sourceURL, destinationURL) = try makeMonthSource()
        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )

        let events = try await Self.collect(
            try engine.start(
                RunConfiguration(mode: .preview, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
            )
        )

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected complete event")
        }
        XCTAssertEqual(summary.status, .dryRunFinished)
        XCTAssertEqual(summary.metrics.newFilesByMonth, ["2024-03": 2, "2024-02": 1])
    }

    @MainActor
    func testTransferSummaryCarriesReceiptPath() async throws {
        let (sourceURL, destinationURL) = try makeMonthSource()
        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )

        let events = try await Self.collect(
            try engine.start(
                RunConfiguration(mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
            )
        )

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected completion summary")
        }
        XCTAssertEqual(summary.status, .finished)

        let receiptPath = try XCTUnwrap(summary.artifacts.receiptPath, "A finished copy publishes its receipt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: receiptPath))
        let name = URL(fileURLWithPath: receiptPath).lastPathComponent
        XCTAssertTrue(name.hasPrefix("audit_receipt_") && name.hasSuffix(".json"), name)
        XCTAssertEqual(
            URL(fileURLWithPath: receiptPath).deletingLastPathComponent().path,
            summary.artifacts.logsDirectoryPath
        )
        XCTAssertEqual(receiptURLs(in: destinationURL).map(\.lastPathComponent), [name])
        // The rest of the artifacts are exactly what the executor reported.
        XCTAssertEqual(summary.artifacts.destinationRoot, destinationURL.path)
        XCTAssertNotNil(summary.artifacts.logFilePath)
    }

    func testReceiptURLPicksTheLastReceiptNamingTheRun() throws {
        let logs = temporaryDirectoryURL.appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let runID = UUID()
        let otherRunID = UUID()
        for name in [
            "audit_receipt_20260101_000000_\(runID.uuidString).json",
            "audit_receipt_20260102_000000_\(runID.uuidString).json",
            "audit_receipt_20260103_000000_\(otherRunID.uuidString).json",
            "audit_receipt_20260104_000000_\(runID.uuidString).json.spool",
            "dedupe_audit_receipt_20260105_000000_\(runID.uuidString).json",
        ] {
            try Data("{}".utf8).write(to: logs.appendingPathComponent(name))
        }

        XCTAssertEqual(
            SwiftOrganizerEngine.receiptURL(runID: runID, logsDirectoryPath: logs.path)?.lastPathComponent,
            "audit_receipt_20260102_000000_\(runID.uuidString).json"
        )
        XCTAssertNil(SwiftOrganizerEngine.receiptURL(runID: UUID(), logsDirectoryPath: logs.path))
        XCTAssertNil(SwiftOrganizerEngine.receiptURL(runID: runID, logsDirectoryPath: nil))
    }

    /// A month request is a question, not a run. It must answer with the month
    /// batch and leave the destination exactly as a preview would.
    @MainActor
    func testMonthRequestCopiesNothingAndReservesNothing() async throws {
        let (sourceURL, destinationURL) = try makeMonthSource()
        let sourceDigests = try Self.mediaDigests(under: sourceURL)
        let authorizer = RecordingAuthorizer()
        let engine = SwiftOrganizerEngine(
            authorizer: authorizer,
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )

        let stream = try engine.start(
            RunConfiguration(mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path),
            batch: FreeTestBatchSelection(requestingMonth: FreeMonthRequest(key: "2024-03", limit: 2))
        )

        do {
            _ = try await Self.collect(stream)
            return XCTFail("A month request must answer with a proposal, never run to completion")
        } catch let error as TrialAuthorizationError {
            guard case let .allowanceSpent(refusal) = error.refusal else {
                return XCTFail("Expected the proposal's refusal, got \(error.refusal)")
            }
            XCTAssertEqual(refusal.meter, .organize)
            XCTAssertEqual(refusal.requested, 3)
            XCTAssertEqual(refusal.remaining, 2)
            XCTAssertEqual(error.offeredBatch?.monthKey, "2024-03")
            XCTAssertEqual(error.offeredBatch?.wasRequested, true)
            XCTAssertEqual(error.offeredBatch?.includedCount, 2)
            XCTAssertEqual(error.offeredBatch?.deferredCount, 1)
        }

        XCTAssertTrue(Self.mediaURLs(under: destinationURL).isEmpty, "A request copies no media")
        XCTAssertTrue(receiptURLs(in: destinationURL).isEmpty, "A request writes no receipt")
        let queuedJobs = try Self.withDatabaseWhenReady(
            at: destinationURL.appendingPathComponent(".organize_cache.db")
        ) { try $0.loadQueuedJobs() }
        XCTAssertTrue(queuedJobs.isEmpty, "A request enqueues nothing, got \(queuedJobs)")
        XCTAssertEqual(authorizer.authorizeCallCount, 0, "A request never reaches the trial gate")
        XCTAssertEqual(authorizer.finalizeCallCount + authorizer.releaseCallCount, 0)
        XCTAssertEqual(try Self.mediaDigests(under: sourceURL), sourceDigests)
    }

    // AGENTS-INVARIANT: 1
    @MainActor
    func testConfirmedMonthBatchCopiesOnlyTheListedFiles() async throws {
        let (sourceURL, destinationURL) = try makeMonthSource()
        let sourceDigests = try Self.mediaDigests(under: sourceURL)
        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 2, dedupeFiles: 1))
        let engine = meteredEngine(ledger: ledger)
        let configuration = RunConfiguration(
            mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path
        )

        // The person asks for March; the engine answers with the files to list.
        var proposed: FreeTestBatch?
        do {
            _ = try await Self.collect(
                try engine.start(
                    configuration,
                    batch: FreeTestBatchSelection(requestingMonth: FreeMonthRequest(key: "2024-03", limit: 2))
                )
            )
            return XCTFail("A request must answer with a proposal")
        } catch let error as TrialAuthorizationError {
            proposed = error.offeredBatch
        }
        let batch = try XCTUnwrap(proposed)
        XCTAssertEqual(batch.includedCount, 2)
        XCTAssertEqual(try ledger.balance(accountKey: Self.testAccountKey).usage.organizeUsed, 0)

        // The confirmation runs exactly the listed files and nothing else.
        let events = try await Self.collect(try engine.start(configuration, batch: batch.selection))

        guard case let .complete(summary)? = events.last else {
            return XCTFail("Expected completion summary")
        }
        XCTAssertEqual(summary.status, .finished)
        XCTAssertEqual(summary.metrics.copiedCount, 2)
        XCTAssertEqual(summary.copiedBatchSourcePaths, Set(batch.included.map(\.sourcePath)))

        XCTAssertEqual(Self.mediaURLs(under: destinationURL).count, 2)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destinationURL.appendingPathComponent("2024/03/02/2024-03-02_001.jpg").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destinationURL.appendingPathComponent("2024/03/03/2024-03-03_001.jpg").path
        ))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: destinationURL.appendingPathComponent("2024/02").path),
            "February was not in the confirmed batch"
        )
        XCTAssertEqual(try Self.mediaDigests(under: sourceURL), sourceDigests, "Every source file is byte-for-byte unchanged")
        XCTAssertEqual(try ledger.balance(accountKey: Self.testAccountKey).usage.organizeUsed, 2)
        XCTAssertTrue(try ledger.openReservations().isEmpty)
    }

    /// Confirming a batch does not bypass the gate: the real authorization runs
    /// on the confirmed count, and a smaller allowance still refuses it.
    @MainActor
    func testConfirmedMonthBatchStillRefusedWhenAllowanceTooSmall() async throws {
        let (sourceURL, destinationURL) = try makeMonthSource()
        let sourceDigests = try Self.mediaDigests(under: sourceURL)
        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 1, dedupeFiles: 1))
        let engine = meteredEngine(ledger: ledger)
        let configuration = RunConfiguration(
            mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path
        )

        // A batch of two, as a screen that showed a limit of two would have proposed it.
        var proposed: FreeTestBatch?
        do {
            _ = try await Self.collect(
                try engine.start(
                    configuration,
                    batch: FreeTestBatchSelection(requestingMonth: FreeMonthRequest(key: "2024-03", limit: 2))
                )
            )
            return XCTFail("A request must answer with a proposal")
        } catch let error as TrialAuthorizationError {
            proposed = error.offeredBatch
        }
        let batch = try XCTUnwrap(proposed)
        XCTAssertEqual(batch.includedCount, 2)

        do {
            _ = try await Self.collect(try engine.start(configuration, batch: batch.selection))
            XCTFail("Two files against one remaining must be refused")
        } catch let error as TrialAuthorizationError {
            guard case let .allowanceSpent(refusal) = error.refusal else {
                return XCTFail("Expected a spent allowance, got \(error.refusal)")
            }
            XCTAssertEqual(refusal.requested, 2)
            XCTAssertEqual(refusal.remaining, 1)
            // The refusal still offers a month batch that does fit: never more than what is left.
            XCTAssertLessThanOrEqual(error.offeredBatch?.includedCount ?? 0, 1)
            XCTAssertEqual(error.offeredBatch?.wasRequested, false)
        }

        XCTAssertTrue(Self.mediaURLs(under: destinationURL).isEmpty, "A refused batch copies nothing")
        XCTAssertTrue(receiptURLs(in: destinationURL).isEmpty, "A refused batch writes no receipt")
        XCTAssertEqual(try Self.mediaDigests(under: sourceURL), sourceDigests)
        XCTAssertEqual(try ledger.balance(accountKey: Self.testAccountKey).usage.organizeUsed, 0)
        XCTAssertTrue(try ledger.openReservations().isEmpty)
    }

    private static func mediaURLs(under root: URL) -> [URL] {
        FileManager.default
            .enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension.lowercased() == "jpg" } ?? []
    }

    /// Path → content digest, so "unchanged" means the bytes, not just the name.
    private static func mediaDigests(under root: URL) throws -> [String: String] {
        let hasher = FileIdentityHasher()
        var digests: [String: String] = [:]
        for url in mediaURLs(under: root) {
            digests[url.path] = try hasher.hashIdentity(at: url).rawValue
        }
        return digests
    }

    /// The kernel-canonical form of a path, resolving firmlinks (e.g.
    /// /var -> /private/var) that `URL.resolvingSymlinksInPath()` leaves
    /// alone. `MediaDiscovery` reports paths in this canonical form, so a
    /// test confirming a batch against a literal path built from
    /// `FileManager.default.temporaryDirectory` has to match it here first.
    private static func canonicalPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func collect(_ stream: AsyncThrowingStream<RunEvent, Error>) async throws -> [RunEvent] {
        var events: [RunEvent] = []
        for try await event in stream {
            events.append(event)
        }
        return events
    }

    private static func withDatabaseWhenReady<T>(
        at url: URL,
        attempts: Int = 50,
        delayNanoseconds: UInt64 = 20_000_000,
        body: (OrganizerDatabase) throws -> T
    ) throws -> T {
        var lastError: Error?

        for attempt in 0..<attempts {
            do {
                let database = try OrganizerDatabase(url: url, readOnly: true)
                defer { database.close() }
                return try body(database)
            } catch {
                lastError = error
                if attempt + 1 < attempts {
                    Thread.sleep(forTimeInterval: TimeInterval(delayNanoseconds) / 1_000_000_000)
                }
            }
        }

        throw lastError ?? TestFailure.expectedFailure("Timed out waiting for database access")
    }

    private static func render(_ events: [RunEvent]) -> [String] {
        events.map {
            switch $0 {
            case .startup:
                return "startup"
            case let .phaseStarted(phase, _):
                return "phaseStarted:\(phase.rawValue)"
            case let .phaseCompleted(phase, _):
                return "phaseCompleted:\(phase.rawValue)"
            case let .copyPlanReady(count, _):
                return "copyPlanReady:\(count)"
            case let .complete(summary):
                return "complete:\(summary.status.rawValue)"
            case let .issue(issue):
                return "issue:\(issue.message)"
            case let .phaseProgress(phase, completed, total, _, _, _, _):
                return "phaseProgress:\(phase.rawValue):\(completed)/\(total)"
            case let .prompt(message):
                return "prompt:\(message)"
            case let .dateHistogram(buckets):
                return "dateHistogram:\(buckets.count)"
            }
        }
    }
}

extension SwiftOrganizerEngineIntegrationTests {
    @MainActor
    func testRevertStreamsProgressAndCompletesWithRevertedStatus() async throws {
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        // Drop a real file in the destination, hash it, and synthesize a receipt
        // that points at it with the matching hash.
        let photoURL = destinationURL.appendingPathComponent("2024/04/08/2024-04-08_001.HEIC", isDirectory: false)
        try FileManager.default.createDirectory(
            at: photoURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("photo-bytes".utf8).write(to: photoURL)
        let identity = try FileIdentityHasher().hashIdentity(at: photoURL)

        let receiptURL = destinationURL.appendingPathComponent("audit_receipt_test.json")
        let receiptJSON = """
        {
            "timestamp": "2026-04-24T10:00:00",
            "total_jobs": 1,
            "status": "COMPLETED",
            "transfers": [
                { "source": "/src/photo.HEIC", "dest": "\(photoURL.path)", "hash": "\(identity.rawValue)" }
            ]
        }
        """
        try Data(receiptJSON.utf8).write(to: receiptURL)

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(profiles: [], profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml"))
        )

        let stream = try engine.revert(receiptURL: receiptURL, destinationRoot: destinationURL.path)

        var sawStartup = false
        var sawPhaseStarted = false
        var sawPhaseProgress = false
        var sawPhaseCompleted = false
        var summary: RunSummary?

        for try await event in stream {
            switch event {
            case .startup: sawStartup = true
            case .phaseStarted(let phase, _) where phase == .revert: sawPhaseStarted = true
            case .phaseProgress(let phase, _, _, _, _, _, _) where phase == .revert: sawPhaseProgress = true
            case .phaseCompleted(let phase, _) where phase == .revert: sawPhaseCompleted = true
            case let .complete(s): summary = s
            default: break
            }
        }

        XCTAssertTrue(sawStartup)
        XCTAssertTrue(sawPhaseStarted)
        XCTAssertTrue(sawPhaseProgress)
        XCTAssertTrue(sawPhaseCompleted)
        XCTAssertEqual(summary?.status, .reverted)
        XCTAssertEqual(summary?.metrics.revertedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: photoURL.path))
    }

    @MainActor
    func testReorganizeStreamsMovesAndCompletesWithReorganizedStatus() async throws {
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        // Three flat files; reorganize → YYYY/MM/DD.
        for name in ["2024-04-08_001.HEIC", "2024-04-08_002.HEIC", "2024-04-09_001.HEIC"] {
            try Data("x".utf8).write(to: destinationURL.appendingPathComponent(name))
        }

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(profiles: [], profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml"))
        )

        let stream = try engine.reorganize(
            destinationRoot: destinationURL.path,
            targetStructure: .yyyyMMDD
        )

        var planReadyCount = 0
        var summary: RunSummary?
        var phaseProgressCount = 0
        for try await event in stream {
            switch event {
            case let .copyPlanReady(count, _): planReadyCount = count
            case .phaseProgress(let phase, _, _, _, _, _, _) where phase == .reorganize: phaseProgressCount += 1
            case let .complete(s): summary = s
            default: break
            }
        }

        XCTAssertEqual(planReadyCount, 3)
        XCTAssertEqual(phaseProgressCount, 3)
        XCTAssertEqual(summary?.status, .reorganized)
        XCTAssertEqual(summary?.metrics.movedCount, 3)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destinationURL.appendingPathComponent("2024/04/08/2024-04-08_001.HEIC").path
        ))
    }

    @MainActor
    func testReorganizeReportsNothingToReorganizeForAlreadyConformantLayout() async throws {
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let nestedDir = destinationURL.appendingPathComponent("2024/04/08", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: nestedDir.appendingPathComponent("2024-04-08_001.HEIC"))

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(profiles: [], profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml"))
        )

        let stream = try engine.reorganize(
            destinationRoot: destinationURL.path,
            targetStructure: .yyyyMMDD
        )

        var summary: RunSummary?
        for try await event in stream {
            if case let .complete(s) = event { summary = s }
        }

        XCTAssertEqual(summary?.status, .nothingToReorganize)
        XCTAssertEqual(summary?.metrics.movedCount, 0)
    }

    @MainActor
    func testRevertThrowsForMissingReceipt() throws {
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        let missingReceipt = destinationURL.appendingPathComponent("does-not-exist.json")

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(profiles: [], profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml"))
        )

        XCTAssertThrowsError(try engine.revert(receiptURL: missingReceipt, destinationRoot: destinationURL.path))
    }

    @MainActor
    func testRevertQuarantinesMalformedReceipt() throws {
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        let receiptURL = destinationURL.appendingPathComponent("audit_receipt_bad.json")
        try Data("{not valid json".utf8).write(to: receiptURL)

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(profiles: [], profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml"))
        )

        XCTAssertThrowsError(try engine.revert(receiptURL: receiptURL, destinationRoot: destinationURL.path)) { error in
            guard case RevertExecutorError.invalidReceipt = error else {
                XCTFail("Expected invalidReceipt, got \(error)")
                return
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: receiptURL.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destinationURL.appendingPathComponent("audit_receipt_bad.corrupt").path
        ))
    }

    @MainActor
    func testRevertDoesNotQuarantineUnreadableReceipt() throws {
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        let receiptURL = destinationURL.appendingPathComponent("audit_receipt_directory.json", isDirectory: true)
        try FileManager.default.createDirectory(at: receiptURL, withIntermediateDirectories: true)

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(profiles: [], profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml"))
        )

        XCTAssertThrowsError(try engine.revert(receiptURL: receiptURL, destinationRoot: destinationURL.path)) { error in
            guard case RevertExecutorError.receiptUnreadable = error else {
                XCTFail("Expected receiptUnreadable, got \(error)")
                return
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: receiptURL.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: destinationURL.appendingPathComponent("audit_receipt_directory.corrupt").path
        ))
    }

    // MARK: - Source/destination disjointness preflight

    @MainActor
    private func makeEngine() -> SwiftOrganizerEngine {
        SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )
    }

    private func assertOverlapRejected(
        _ error: Error,
        _ expected: SourceDestinationDisjointness.Conflict,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard case let OrganizerEngineError.sourceOverlapsDestination(conflict) = error else {
            XCTFail("Expected sourceOverlapsDestination, got \(error)", file: file, line: line)
            return
        }
        XCTAssertEqual(conflict, expected, file: file, line: line)
    }

    /// The engine's refusal names the mode with its Core wording; the app's
    /// plain wording must not leak into engine and CLI error text.
    @MainActor
    func testEngineErrorTextUsesTheCoreModeTitle() throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        let configuration = RunConfiguration(mode: .revert, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
        let engine = makeEngine()

        XCTAssertThrowsError(try engine.start(configuration)) { error in
            XCTAssertEqual(
                error.localizedDescription.contains("Revert runs must be started from their matching app action."),
                true,
                "\(error.localizedDescription)"
            )
        }
        XCTAssertThrowsError(try engine.resume(configuration)) { error in
            XCTAssertEqual(
                error.localizedDescription.contains("Revert runs cannot be resumed."),
                true,
                "\(error.localizedDescription)"
            )
        }
    }

    // AGENTS-INVARIANT: 21
    @MainActor
    func testPreflightRejectsSourceInsideDestination() async throws {
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let sourceURL = destinationURL.appendingPathComponent("incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)

        do {
            _ = try await makeEngine().preflight(
                RunConfiguration(mode: .preview, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
            )
            XCTFail("Preflight must reject a source inside the destination")
        } catch {
            assertOverlapRejected(error, .sourceInsideDestination)
        }
    }

    // AGENTS-INVARIANT: 21
    @MainActor
    func testPreflightRejectsDestinationInsideSource() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("photos", isDirectory: true)
        let destinationURL = sourceURL.appendingPathComponent("organized", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        do {
            _ = try await makeEngine().preflight(
                RunConfiguration(mode: .transfer, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
            )
            XCTFail("Preflight must reject a destination inside the source")
        } catch {
            assertOverlapRejected(error, .destinationInsideSource)
        }
    }

    // AGENTS-INVARIANT: 21
    @MainActor
    func testPreflightRejectsEqualSourceAndDestination() async throws {
        let folderURL = temporaryDirectoryURL.appendingPathComponent("same", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        do {
            _ = try await makeEngine().preflight(
                RunConfiguration(mode: .preview, sourcePath: folderURL.path, destinationPath: folderURL.path)
            )
            XCTFail("Preflight must reject source == destination")
        } catch {
            assertOverlapRejected(error, .sourceInsideDestination)
        }
    }

    /// The guard runs at every engine entry point, not only preflight —
    /// a destination that changed after folder selection cannot slip an
    /// overlapping pair into `start` or `resume` (TOCTOU).
    // AGENTS-INVARIANT: 21
    @MainActor
    func testStartAndResumeRejectOverlapEvenWhenPreflightWasSkipped() throws {
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let sourceURL = destinationURL.appendingPathComponent("incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)

        let configuration = RunConfiguration(
            mode: .transfer,
            sourcePath: sourceURL.path,
            destinationPath: destinationURL.path
        )
        let engine = makeEngine()

        XCTAssertThrowsError(try engine.start(configuration)) { error in
            assertOverlapRejected(error, .sourceInsideDestination)
        }
        XCTAssertThrowsError(try engine.resume(configuration)) { error in
            assertOverlapRejected(error, .sourceInsideDestination)
        }
    }

    /// A symlinked alias of the destination (or a folder inside it) used
    /// as the source must be caught: containment resolves existing
    /// symlinks before comparing.
    // AGENTS-INVARIANT: 21
    @MainActor
    func testPreflightRejectsSymlinkedSourceAliasIntoDestination() async throws {
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let insideURL = destinationURL.appendingPathComponent("2024", isDirectory: true)
        try FileManager.default.createDirectory(at: insideURL, withIntermediateDirectories: true)
        let aliasURL = temporaryDirectoryURL.appendingPathComponent("alias-source")
        try FileManager.default.createSymbolicLink(at: aliasURL, withDestinationURL: insideURL)

        do {
            _ = try await makeEngine().preflight(
                RunConfiguration(mode: .preview, sourcePath: aliasURL.path, destinationPath: destinationURL.path)
            )
            XCTFail("Preflight must reject a symlinked source alias inside the destination")
        } catch {
            assertOverlapRejected(error, .sourceInsideDestination)
        }
    }

    // AGENTS-INVARIANT: 21
    @MainActor
    func testPreflightAcceptsDisjointSiblingFolders() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let preflight = try await makeEngine().preflight(
            RunConfiguration(mode: .preview, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
        )
        XCTAssertEqual(preflight.resolvedSourcePath, sourceURL.path)
        XCTAssertEqual(preflight.resolvedDestinationPath, destinationURL.path)
    }

    /// A sibling folder whose name shares a prefix with the destination
    /// ("dest" vs "dest-archive") must NOT be treated as overlapping —
    /// containment is path-component-based, not string-prefix-based.
    // AGENTS-INVARIANT: 21
    @MainActor
    func testPreflightAcceptsSharedNamePrefixSiblings() async throws {
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("dest-archive", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let preflight = try await makeEngine().preflight(
            RunConfiguration(mode: .preview, sourcePath: sourceURL.path, destinationPath: destinationURL.path)
        )
        XCTAssertEqual(preflight.resolvedSourcePath, sourceURL.path)
    }

    /// The user-facing copy for overlap rejections must be plain,
    /// actionable, and reassure that nothing was changed.
    @MainActor
    func testOverlapErrorCopyIsPlainAndReassuring() {
        let sourceInside = OrganizerEngineError.sourceOverlapsDestination(.sourceInsideDestination)
        let destinationInside = OrganizerEngineError.sourceOverlapsDestination(.destinationInsideSource)

        let sourceText = sourceInside.errorDescription ?? ""
        let destinationText = destinationInside.errorDescription ?? ""

        XCTAssertTrue(sourceText.contains("inside the destination folder"))
        XCTAssertTrue(sourceText.contains("No files were changed."))
        XCTAssertTrue(destinationText.contains("inside a folder you chose to organize"))
        XCTAssertTrue(destinationText.contains("No files were changed."))
    }

    // AGENTS-INVARIANT: 9
    @MainActor
    func testFreshTransferDoesNotExecuteLeftoverPendingJobsFromPriorRun() async throws {
        let staleSourceDir = temporaryDirectoryURL.appendingPathComponent("stale-source", isDirectory: true)
        let freshSourceDir = temporaryDirectoryURL.appendingPathComponent("fresh-source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: staleSourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: freshSourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let staleFile = staleSourceDir.appendingPathComponent("stale.jpg")
        let freshFile = freshSourceDir.appendingPathComponent("fresh.jpg")
        try Data("stale-photo-bytes".utf8).write(to: staleFile)
        try Data("fresh-photo-bytes".utf8).write(to: freshFile)
        let staleIdentity = try FileIdentityHasher().hashIdentity(at: staleFile)
        let staleDest = destinationURL.appendingPathComponent("2020/01/2020-01-01_001.jpg")

        // Seed a leftover PENDING CopyJob from a previous runID.
        let database = try OrganizerDatabase(
            url: destinationURL.appendingPathComponent(".organize_cache.db")
        )
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: staleFile.path,
                destinationPath: staleDest.path,
                hash: staleIdentity.rawValue,
                status: .pending,
                runID: UUID()
            ),
        ])
        database.close()

        let engine = makeEngine()
        let stream = try engine.start(
            RunConfiguration(
                mode: .transfer,
                sourcePath: freshSourceDir.path,
                destinationPath: destinationURL.path,
                verifyCopies: true
            )
        )
        var summary: RunSummary?
        for try await event in stream {
            if case let .complete(completed) = event {
                summary = completed
            }
        }

        XCTAssertEqual(summary?.metrics.copiedCount, 1, "Fresh transfer must copy only its own planned files, not leftover pending jobs")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: staleDest.path),
            "Leftover PENDING CopyJob from a prior run must never be executed by a fresh transfer"
        )
    }

    // CF-49: If executeQueuedJobs throws after authorizeTransfer reserved work
    // (with zero files copied), releaseMeteredWork must release the reservation
    // and clear that run's unexecuted pending rows so allowance is never leaked.
    @MainActor
    func testThrowingExecuteQueuedJobsReleasesTrialReservationWhenNothingCopied() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftOrganizerEngineCF49-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sourceURL = tempRoot.appendingPathComponent("cf49-src", isDirectory: true)
        let destinationURL = tempRoot.appendingPathComponent("cf49-dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        try Data("photo-a".utf8).write(to: sourceURL.appendingPathComponent("IMG_0001.JPG"))
        try Data("photo-b".utf8).write(to: sourceURL.appendingPathComponent("IMG_0002.JPG"))

        let logsURL = destinationURL.appendingPathComponent(".organize_logs", isDirectory: true)

        let authorizer = SlowAuthorizer()
        authorizer.whileAuthorizing = {
            // Replace `.organize_logs` with a regular file right before enqueue/execute so
            // `TransferExecutor.executeQueuedJobs` throws before copying any file.
            try? FileManager.default.removeItem(at: logsURL)
            try? Data("blocker".utf8).write(to: logsURL)
        }
        defer { try? FileManager.default.removeItem(at: logsURL) }

        let engine = SwiftOrganizerEngine(
            authorizer: authorizer,
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: tempRoot.appendingPathComponent("profiles.yaml")
            )
        )
        let stream = try engine.start(
            RunConfiguration(
                mode: .transfer,
                sourcePath: sourceURL.path,
                destinationPath: destinationURL.path,
                verifyCopies: true
            )
        )

        var threwError = false
        do {
            for try await _ in stream {}
        } catch {
            threwError = true
        }

        XCTAssertTrue(threwError, "executeQueuedJobs must throw when .organize_logs is a symlink")
        XCTAssertEqual(
            authorizer.releasedRunIDs.count,
            1,
            "Reservation must be released when executeQueuedJobs throws before copying any files"
        )
        XCTAssertTrue(authorizer.finalizedRunIDs.isEmpty)

        let dbURL = destinationURL.appendingPathComponent(".organize_cache.db")
        let database = try OrganizerDatabase(url: dbURL, readOnly: true)
        defer { database.close() }
        XCTAssertEqual(
            try database.pendingJobCount(),
            0,
            "Unexecuted pending rows for a released run must be cleared to prevent free resume"
        )
    }

    // CF-49 negative: a successful transfer must finalize (not release) its reservation.
    @MainActor
    func testSuccessfulTransferFinalizesRatherThanReleasesTrialReservation() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftOrganizerEngineCF49Success-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sourceURL = tempRoot.appendingPathComponent("src", isDirectory: true)
        let destinationURL = tempRoot.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        try Data("photo-ok".utf8).write(to: sourceURL.appendingPathComponent("IMG_0001.JPG"))

        let authorizer = SlowAuthorizer()
        let engine = SwiftOrganizerEngine(
            authorizer: authorizer,
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: tempRoot.appendingPathComponent("profiles.yaml")
            )
        )
        let stream = try engine.start(
            RunConfiguration(
                mode: .transfer,
                sourcePath: sourceURL.path,
                destinationPath: destinationURL.path,
                verifyCopies: true
            )
        )
        var summary: RunSummary?
        for try await event in stream {
            if case let .complete(completed) = event {
                summary = completed
            }
        }

        XCTAssertEqual(summary?.status, .finished)
        XCTAssertEqual(summary?.metrics.copiedCount, 1)
        XCTAssertEqual(authorizer.finalizedRunIDs.count, 1, "Successful transfer must finalize reservation")
        XCTAssertTrue(authorizer.releasedRunIDs.isEmpty, "Successful transfer must never release reservation")
    }
}

/// Permits everything, but runs `whileAuthorizing` inside the gate's suspension
/// — standing in for a StoreKit round-trip slow enough for the user to cancel
/// during it — and records what was settled or given back.
private final class SlowAuthorizer: TrialAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private var released: [UUID] = []
    private var finalized: [UUID] = []

    /// Set before the run starts and not mutated afterwards.
    var whileAuthorizing: (@Sendable () async -> Void)?
    var whileFinalizing: (@Sendable () async -> Void)?

    var releasedRunIDs: [UUID] { lock.withLock { released } }
    var finalizedRunIDs: [UUID] { lock.withLock { finalized } }

    func authorizeMeteredWork(
        runID: UUID,
        meter: TrialMeter,
        count: Int,
        destinationRoot: String?
    ) async -> TrialAuthorization {
        await whileAuthorizing?()
        return .permitted
    }

    func finalizeMeteredWork(runID: UUID, actualCount: Int) async {
        await whileFinalizing?()
        lock.withLock { finalized.append(runID) }
    }

    func releaseMeteredWork(runID: UUID) async {
        lock.withLock { released.append(runID) }
    }

    func authorizeUnlockOnlyWork() async -> TrialAuthorization { .permitted }
}

/// Permits everything and counts every call, so a test can prove the gate was
/// never reached.
private final class RecordingAuthorizer: TrialAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private var authorized = 0
    private var finalized = 0
    private var released = 0

    var authorizeCallCount: Int { lock.withLock { authorized } }
    var finalizeCallCount: Int { lock.withLock { finalized } }
    var releaseCallCount: Int { lock.withLock { released } }

    func authorizeMeteredWork(
        runID: UUID,
        meter: TrialMeter,
        count: Int,
        destinationRoot: String?
    ) async -> TrialAuthorization {
        lock.withLock { authorized += 1 }
        return .permitted
    }

    func finalizeMeteredWork(runID: UUID, actualCount: Int) async {
        lock.withLock { finalized += 1 }
    }

    func releaseMeteredWork(runID: UUID) async {
        lock.withLock { released += 1 }
    }

    func authorizeUnlockOnlyWork() async -> TrialAuthorization {
        lock.withLock { authorized += 1 }
        return .permitted
    }
}

private final class TestProfilesRepository: ProfilesRepositorying {
    private var profiles: [Profile]
    private let storedProfilesFileURL: URL

    init(profiles: [Profile], profilesFileURL: URL) {
        self.profiles = profiles
        self.storedProfilesFileURL = profilesFileURL
    }

    func profilesFileURL() -> URL {
        storedProfilesFileURL
    }

    func loadProfiles() throws -> [Profile] {
        profiles
    }

    func save(profile: Profile) throws {
        profiles.removeAll { $0.name == profile.name }
        profiles.append(profile)
    }

    func deleteProfile(named name: String) throws {
        profiles.removeAll { $0.name == name }
    }
}

extension SwiftOrganizerEngineIntegrationTests {
    // AGENTS-INVARIANT: 19
    @MainActor
    func testReview21RenameDestination() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let fileURL = sourceURL.appendingPathComponent("incoming/photo.jpg")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("resume-data".utf8).write(to: fileURL)
        let identity = try FileIdentityHasher().hashIdentity(at: fileURL)

        let database = try OrganizerDatabase(url: destinationURL.appendingPathComponent(".organize_cache.db"))
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: fileURL.path,
                destinationPath: destinationURL.appendingPathComponent("2023/06/15/2023-06-15_001.jpg").path,
                hash: identity.rawValue,
                status: .pending
            )
        ])
        database.close()

        let authorizer = RecordingAuthorizer()
        let engine = SwiftOrganizerEngine(
            authorizer: authorizer,
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )

        let moved = temporaryDirectoryURL.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: destinationURL, to: moved)
        let prepared = try await engine.prepare(
            RunConfiguration(
                mode: .transfer,
                sourcePath: sourceURL.path,
                destinationPath: moved.path
            )
        )
        defer { prepared.lease.release() }
        do {
            _ = try await Self.collect(engine.resume(prepared.preflight.configuration))
            XCTFail("A renamed queue must not be resumed")
        } catch OrganizerEngineError.invalidPreflight(let message) {
            XCTAssertTrue(message.contains("Start Over"))
        }
        XCTAssertEqual(authorizer.authorizeCallCount, 0)
        let reopened = try OrganizerDatabase(url: moved.appendingPathComponent(".organize_cache.db"))
        defer { reopened.close() }
        XCTAssertEqual(try reopened.pendingJobCount(), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationURL.path))

        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: destinationURL.appendingPathComponent("2023/06/15/2023-06-15_001.jpg").path))
    }
    // AGENTS-INVARIANT: 1
    @MainActor
    func testReview21LinkedYear() async throws {
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        let fileURL = sourceURL.appendingPathComponent("camera/IMG_20240102_101010.jpg")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("alpha".utf8).write(to: fileURL)

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TestProfilesRepository(
                profiles: [],
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            )
        )

        try FileManager.default.createSymbolicLink(
            at: destinationURL.appendingPathComponent("2024"), withDestinationURL: sourceURL)
        let prepared = try await engine.prepare(
            RunConfiguration(
                mode: .transfer,
                sourcePath: sourceURL.path,
                destinationPath: destinationURL.path
            )
        )
        defer { prepared.lease.release() }
        let events = try await Self.collect(engine.start(prepared.preflight.configuration))
        let summary = events.compactMap { event -> RunSummary? in
            if case let .complete(summary) = event { return summary }
            return nil
        }.last
        XCTAssertEqual(summary?.metrics.failedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sourceURL.appendingPathComponent("01").path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: sourceURL.appendingPathComponent("01/02/2024-01-02_001.jpg").path))
    }

}
