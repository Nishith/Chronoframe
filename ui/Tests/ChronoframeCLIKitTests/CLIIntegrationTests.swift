@testable import ChronoframeAppCore
@testable import ChronoframeCLIKit
@testable import ChronoframeCore
import Foundation
import XCTest

final class CLIIntegrationTests: XCTestCase {
    private var temporaryDirectory: URL!
    private var originalProfilesPath: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        originalProfilesPath = ProcessInfo.processInfo.environment["CHRONOFRAME_PROFILES_PATH"]
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CLIIntegrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let originalProfilesPath {
            setenv("CHRONOFRAME_PROFILES_PATH", originalProfilesPath, 1)
        } else {
            unsetenv("CHRONOFRAME_PROFILES_PATH")
        }
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
        temporaryDirectory = nil
        try super.tearDownWithError()
    }

    @MainActor
    func testDryRunJSONWritesReportAndCompleteArtifacts() async throws {
        let source = try makeDirectory("source")
        let destination = try makeDirectory("destination")
        let sourceFile = source.appendingPathComponent("camera/IMG_20240501_120000.jpg")
        try writeFile(sourceFile, contents: "dry-run")

        let recorder = LineRecorder()
        let exitCode = await ChronoframeCLI.run(
            arguments: [
                "--source", source.path,
                "--dest", destination.path,
                "--dry-run",
                "--json",
                "--workers", "1",
            ],
            output: recorder.append
        )

        XCTAssertEqual(exitCode, 0)
        let complete = try lastJSONPayload(ofType: "complete", in: recorder.lines)
        XCTAssertEqual(complete["status"] as? String, "dry_run_finished")

        let artifacts = try XCTUnwrap(complete["artifacts"] as? [String: Any])
        XCTAssertEqual(artifacts["destination"] as? String, destination.path)
        let reportPath = try XCTUnwrap(artifacts["report"] as? String)
        XCTAssertTrue(FileManager.default.fileExists(atPath: reportPath))
        let report = try String(contentsOfFile: reportPath, encoding: .utf8)
        XCTAssertTrue(report.contains("Source,Destination,Hash,Status"))
        XCTAssertTrue(report.contains(sourceFile.path))
        XCTAssertTrue(report.contains("PENDING"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: artifacts["log"] as? String ?? ""))
        XCTAssertTrue(FileManager.default.fileExists(atPath: artifacts["logs_directory"] as? String ?? ""))
    }

    /// The CLI shares SwiftOrganizerEngine's preflight, so an
    /// overlapping source/destination pair is rejected before any work,
    /// with the plain user-facing message and a failure exit code.
    // AGENTS-INVARIANT: 21
    @MainActor
    func testRunRejectsSourceInsideDestination() async throws {
        let destination = try makeDirectory("destination")
        let source = destination.appendingPathComponent("incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try writeFile(source.appendingPathComponent("IMG_20240501_120000.jpg"), contents: "overlap")

        let recorder = LineRecorder()
        let exitCode = await ChronoframeCLI.run(
            arguments: [
                "--source", source.path,
                "--dest", destination.path,
                "--dry-run",
                "--workers", "1",
            ],
            output: recorder.append
        )

        XCTAssertEqual(exitCode, 1)
        XCTAssertTrue(
            recorder.lines.joined(separator: "\n").contains("inside the destination folder"),
            "Overlap rejection must reach the user in plain language"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: destination.appendingPathComponent(".organize_logs").path),
            "A rejected run must not create destination artifacts"
        )
    }

    @MainActor
    func testTransferCopiesByDefaultAndWritesReceipt() async throws {
        let source = try makeDirectory("source")
        let destination = try makeDirectory("destination")
        try writeFile(source.appendingPathComponent("camera/IMG_20240501_120000.jpg"), contents: "transfer")

        let recorder = LineRecorder()
        let exitCode = await ChronoframeCLI.run(
            arguments: [
                "--source", source.path,
                "--dest", destination.path,
                "--yes",
                "--workers", "1",
            ],
            output: recorder.append
        )

        XCTAssertEqual(exitCode, 0)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("2024/05/01/2024-05-01_001.jpg").path
        ))

        let logsDirectory = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        let receiptURLs = try FileManager.default.contentsOfDirectory(at: logsDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("audit_receipt_") && $0.pathExtension == "json" }
        XCTAssertEqual(receiptURLs.count, 1)
        let receiptData = try Data(contentsOf: receiptURLs[0])
        let receipt = try JSONSerialization.jsonObject(with: receiptData) as? [String: Any]
        XCTAssertEqual(receipt?["status"] as? String, "COMPLETED")
        XCTAssertEqual(receipt?["total_jobs"] as? Int, 1)
    }

    @MainActor
    func testProfileResolutionUsesProfilesPathEnvironmentOverride() async throws {
        let source = try makeDirectory("profile-source")
        let destination = try makeDirectory("profile-destination")
        try writeFile(source.appendingPathComponent("IMG_20240602_080000.jpg"), contents: "profile")

        let profilesURL = temporaryDirectory.appendingPathComponent("profiles.yaml")
        try """
        camera:
          source: "\(source.path)"
          dest: "\(destination.path)"

        """.write(to: profilesURL, atomically: true, encoding: .utf8)
        setenv("CHRONOFRAME_PROFILES_PATH", profilesURL.path, 1)

        let recorder = LineRecorder()
        let exitCode = await ChronoframeCLI.run(
            arguments: ["--profile", "camera", "--dry-run", "--json", "--workers", "1"],
            output: recorder.append
        )

        XCTAssertEqual(exitCode, 0)
        let complete = try lastJSONPayload(ofType: "complete", in: recorder.lines)
        let artifacts = try XCTUnwrap(complete["artifacts"] as? [String: Any])
        XCTAssertEqual(artifacts["destination"] as? String, destination.path)
    }

    @MainActor
    func testAssumeYesResumesPendingQueue() async throws {
        let source = try makeDirectory("source")
        let destination = try makeDirectory("destination")
        let sourceFile = source.appendingPathComponent("incoming/photo.jpg")
        try writeFile(sourceFile, contents: "resume")
        let identity = try FileIdentityHasher().hashIdentity(at: sourceFile)

        let resumedDestination = destination.appendingPathComponent("2024/05/03/2024-05-03_001.jpg")
        let database = try OrganizerDatabase(url: destination.appendingPathComponent(".organize_cache.db"))
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: sourceFile.path,
                destinationPath: resumedDestination.path,
                hash: identity.rawValue,
                status: .pending
            ),
        ])
        database.close()

        let recorder = LineRecorder()
        let exitCode = await ChronoframeCLI.run(
            arguments: ["--source", source.path, "--dest", destination.path, "--yes", "--json", "--workers", "1"],
            output: recorder.append
        )

        XCTAssertEqual(exitCode, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: resumedDestination.path))
        let complete = try lastJSONPayload(ofType: "complete", in: recorder.lines)
        let metrics = try XCTUnwrap(complete["metrics"] as? [String: Any])
        XCTAssertEqual(metrics["planned"] as? Int, 1)
        XCTAssertEqual(metrics["copied"] as? Int, 1)
    }

    @MainActor
    func testStartFreshClearsPendingQueueAndReplans() async throws {
        let source = try makeDirectory("source")
        let destination = try makeDirectory("destination")
        let sourceFile = source.appendingPathComponent("IMG_20240704_090000.jpg")
        try writeFile(sourceFile, contents: "fresh")

        let staleSource = temporaryDirectory.appendingPathComponent("stale.jpg")
        try writeFile(staleSource, contents: "stale")
        let staleIdentity = try FileIdentityHasher().hashIdentity(at: staleSource)
        let staleDestination = destination.appendingPathComponent("stale/should-not-copy.jpg")
        let database = try OrganizerDatabase(url: destination.appendingPathComponent(".organize_cache.db"))
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: staleSource.path,
                destinationPath: staleDestination.path,
                hash: staleIdentity.rawValue,
                status: .pending
            ),
        ])
        database.close()

        let recorder = LineRecorder()
        let exitCode = await ChronoframeCLI.run(
            arguments: [
                "--source", source.path,
                "--dest", destination.path,
                "--yes",
                "--start-fresh",
                "--json",
                "--workers", "1",
            ],
            output: recorder.append
        )

        XCTAssertEqual(exitCode, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleDestination.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("2024/07/04/2024-07-04_001.jpg").path
        ))

        let copiedJobs = try withDatabase(at: destination.appendingPathComponent(".organize_cache.db")) { database in
            try database.loadQueuedJobs(status: .copied).map(\.sourcePath)
        }
        XCTAssertEqual(copiedJobs.map(resolvedPath), [resolvedPath(sourceFile.path)])
    }

    @MainActor
    func testRevertAcceptsArbitraryReceiptPathWithDestinationOverride() async throws {
        let destination = try makeDirectory("destination")
        let copiedFile = destination.appendingPathComponent("2024/08/05/2024-08-05_001.jpg")
        try writeFile(copiedFile, contents: "copied")
        let identity = try FileIdentityHasher().hashIdentity(at: copiedFile)
        let receipt = RevertReceipt(
            timestamp: "2026-05-16T12:00:00",
            status: "COMPLETED",
            totalJobs: 1,
            transfers: [
                RevertReceiptTransfer(source: "/source/photo.jpg", dest: copiedFile.path, hash: identity.rawValue),
            ]
        )
        let receiptURL = temporaryDirectory.appendingPathComponent("moved-receipt.json")
        try JSONEncoder().encode(receipt).write(to: receiptURL)

        let recorder = LineRecorder()
        let exitCode = await ChronoframeCLI.run(
            arguments: ["--revert", receiptURL.path, "--dest", destination.path, "--json"],
            output: recorder.append
        )

        XCTAssertEqual(exitCode, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copiedFile.path))
        let complete = try lastJSONPayload(ofType: "complete", in: recorder.lines)
        XCTAssertEqual(complete["status"] as? String, "reverted")
        let metrics = try XCTUnwrap(complete["metrics"] as? [String: Any])
        XCTAssertEqual(metrics["reverted"] as? Int, 1)
    }

    private func writeRevertableReceipt(copiedFile: URL, at receiptURL: URL) throws {
        let identity = try FileIdentityHasher().hashIdentity(at: copiedFile)
        let receipt = RevertReceipt(
            timestamp: "2026-05-16T12:00:00",
            status: "COMPLETED",
            totalJobs: 1,
            transfers: [
                RevertReceiptTransfer(source: "/source/photo.jpg", dest: copiedFile.path, hash: identity.rawValue),
            ]
        )
        try FileManager.default.createDirectory(
            at: receiptURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try JSONEncoder().encode(receipt).write(to: receiptURL)
    }

    /// A receipt that is not inside a `.organize_logs` folder says nothing about
    /// where the destination is, and the receipt does not record it. Without
    /// `--dest` the CLI must refuse instead of treating the receipt's own folder
    /// as the destination boundary, which would widen containment to wherever
    /// the receipt happens to sit.
    // AGENTS-INVARIANT: 8
    @MainActor
    func testRevertWithoutDestRefusesReceiptOutsideOrganizeLogs() async throws {
        let copiedFile = try makeDirectory("elsewhere").appendingPathComponent("photo.jpg")
        try writeFile(copiedFile, contents: "copied")
        let receiptURL = temporaryDirectory.appendingPathComponent("audit_receipt_loose.json")
        try writeRevertableReceipt(copiedFile: copiedFile, at: receiptURL)

        let recorder = LineRecorder()
        let exitCode = await ChronoframeCLI.run(
            arguments: ["--revert", receiptURL.path],
            output: recorder.append
        )

        XCTAssertEqual(exitCode, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedFile.path), "Revert must not touch files")
        XCTAssertTrue(
            recorder.lines.contains { $0.contains("--dest") },
            "Expected an error asking for --dest, got: \(recorder.lines)"
        )
    }

    // AGENTS-INVARIANT: 8
    @MainActor
    func testRevertWithoutDestInfersDestinationFromOrganizeLogsReceipt() async throws {
        let destination = try makeDirectory("destination")
        let copiedFile = destination.appendingPathComponent("2024/08/05/2024-08-05_001.jpg")
        try writeFile(copiedFile, contents: "copied")
        let receiptURL = destination
            .appendingPathComponent(".organize_logs", isDirectory: true)
            .appendingPathComponent("audit_receipt_20260516_120000.json")
        try writeRevertableReceipt(copiedFile: copiedFile, at: receiptURL)

        let recorder = LineRecorder()
        let exitCode = await ChronoframeCLI.run(
            arguments: ["--revert", receiptURL.path, "--json"],
            output: recorder.append
        )

        XCTAssertEqual(exitCode, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copiedFile.path))
    }

    @MainActor
    func testRebuildCacheClearsStaleRowsAndPreservesQueuedJobs() async throws {
        let source = try makeDirectory("source")
        let destination = try makeDirectory("destination")
        let sourceFile = source.appendingPathComponent("IMG_20240906_100000.jpg")
        try writeFile(sourceFile, contents: "rebuild")

        let databaseURL = destination.appendingPathComponent(".organize_cache.db")
        let database = try OrganizerDatabase(url: databaseURL)
        try database.saveRawCacheRecords([
            RawFileCacheRecord(namespace: .source, path: "/stale/source.jpg", hash: "1_stale", size: 1, modificationTime: 1),
            RawFileCacheRecord(namespace: .destination, path: "/stale/dest.jpg", hash: "1_stale", size: 1, modificationTime: 1),
        ])
        try database.enqueueQueuedJobs([
            QueuedCopyJob(sourcePath: "/queued/source.jpg", destinationPath: "/queued/dest.jpg", hash: "1_queued", status: .pending),
        ])
        database.close()

        let recorder = LineRecorder()
        let exitCode = await ChronoframeCLI.run(
            arguments: [
                "--source", source.path,
                "--dest", destination.path,
                "--dry-run",
                "--rebuild-cache",
                "--json",
                "--workers", "1",
            ],
            output: recorder.append
        )

        XCTAssertEqual(exitCode, 0)
        let cacheRows = try withDatabase(at: databaseURL) { database in
            try database.loadRawCacheRecords(namespace: .source) + database.loadRawCacheRecords(namespace: .destination)
        }
        XCTAssertFalse(cacheRows.contains { $0.path == "/stale/source.jpg" || $0.path == "/stale/dest.jpg" })
        XCTAssertTrue(cacheRows.contains { resolvedPath($0.path) == resolvedPath(sourceFile.path) })
        let pendingCount = try withDatabase(at: databaseURL) { database in
            try database.pendingJobCount()
        }
        XCTAssertEqual(pendingCount, 1)
    }

    /// Regression for PHASE2_FINDINGS.md NEW2 — when `--json` is set
    /// without `--yes`, the CLI used to write a human-language prompt
    /// onto stdout (corrupting any pipeline consumer) and then block
    /// indefinitely on stdin. The fix turns this into a fast usage
    /// error (exit 2) before any prompt is written.
    @MainActor
    func testJSONWithoutAssumeYesFailsFastInsteadOfHangingOnAPrompt() async throws {
        let source = try makeDirectory("json-no-yes-source")
        let destination = try makeDirectory("json-no-yes-dest")
        try writeFile(source.appendingPathComponent("camera/IMG_20240501_120000.jpg"), contents: "no-yes")

        let recorder = LineRecorder()
        // `input` must NOT be invoked. If the fix regressed and the CLI
        // tried to prompt, the test would deadlock — fail it deterministically.
        let exitCode = await ChronoframeCLI.run(
            arguments: [
                "--source", source.path,
                "--dest", destination.path,
                "--json",
                "--workers", "1",
            ],
            output: recorder.append,
            input: {
                XCTFail("CLI must not read stdin when --json is set without --yes")
                return nil
            }
        )
        XCTAssertEqual(exitCode, 2, "Usage errors must exit 2, not 0 or 1")
        let joined = recorder.lines.joined(separator: "\n")
        XCTAssertTrue(joined.contains("--json"), "Error message should reference --json")
        XCTAssertTrue(joined.contains("--yes"), "Error message should reference --yes")
        XCTAssertFalse(joined.contains("Resume them?"),
            "Stdout must NOT contain a human-language prompt")
        XCTAssertFalse(joined.contains("Continue?"),
            "Stdout must NOT contain a human-language prompt")
        // NEW12: in --json mode, errors are emitted as JSON events.
        let errorLine = try XCTUnwrap(
            recorder.lines.first { $0.contains("\"type\":\"error\"") },
            "Expected a JSON error event line on stdout"
        )
        let parsed = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(errorLine.utf8)) as? [String: Any]
        )
        XCTAssertEqual(parsed["type"] as? String, "error")
        XCTAssertEqual(parsed["event_version"] as? Int, 1)
        XCTAssertEqual(parsed["kind"] as? String, "usage")
    }

    /// NEW12 regression: parse errors in --json mode must emit a JSON
    /// error event, not a free-form English line.
    @MainActor
    func testJSONParseErrorEmitsJSONErrorEventOnStdout() async throws {
        let recorder = LineRecorder()
        let exitCode = await ChronoframeCLI.run(
            arguments: ["--json", "--workers", "not-an-int"],
            output: recorder.append,
            input: { nil }
        )
        XCTAssertEqual(exitCode, 2)
        let errorLine = try XCTUnwrap(
            recorder.lines.first { $0.contains("\"type\":\"error\"") },
            "Expected a JSON error event line on stdout"
        )
        let parsed = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(errorLine.utf8)) as? [String: Any]
        )
        XCTAssertEqual(parsed["type"] as? String, "error")
        XCTAssertEqual(parsed["event_version"] as? Int, 1)
        XCTAssertEqual(parsed["kind"] as? String, "usage")
        let message = try XCTUnwrap(parsed["message"] as? String)
        XCTAssertTrue(message.contains("--workers"),
            "Error message should reference the offending flag")
    }

    @MainActor
    func testUnreadableOnlyInputReportsFailureAndNonZeroExit() async throws {
        // Finding #4: a source that can't be hashed produces zero planned
        // copies. That must NOT be reported as "Already up to date" / exit 0.
        let source = try makeDirectory("source")
        let destination = try makeDirectory("destination")
        let unreadable = source.appendingPathComponent("camera/IMG_20240501_120000.jpg")
        try writeFile(unreadable, contents: "secret")
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o000)], ofItemAtPath: unreadable.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: unreadable.path
            )
        }

        let recorder = LineRecorder()
        let exitCode = await ChronoframeCLI.run(
            arguments: ["--source", source.path, "--dest", destination.path, "--yes", "--json", "--workers", "1"],
            output: recorder.append
        )

        XCTAssertEqual(exitCode, 1, "An unreadable-only run is not a success")
        let complete = try lastJSONPayload(ofType: "complete", in: recorder.lines)
        XCTAssertEqual(complete["status"] as? String, "failed")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("2024/05/01/2024-05-01_001.jpg").path
        ))
    }

    @MainActor
    func testGenuineNothingToCopyKeepsZeroExit() async throws {
        // Finding #4 regression guard: an honestly clean rerun still exits 0.
        let source = try makeDirectory("source")
        let destination = try makeDirectory("destination")
        try writeFile(source.appendingPathComponent("camera/IMG_20240501_120000.jpg"), contents: "clean")

        let first = LineRecorder()
        let firstExit = await ChronoframeCLI.run(
            arguments: ["--source", source.path, "--dest", destination.path, "--yes", "--workers", "1"],
            output: first.append
        )
        XCTAssertEqual(firstExit, 0)

        let second = LineRecorder()
        let secondExit = await ChronoframeCLI.run(
            arguments: ["--source", source.path, "--dest", destination.path, "--yes", "--json", "--workers", "1"],
            output: second.append
        )
        XCTAssertEqual(secondExit, 0)
        let complete = try lastJSONPayload(ofType: "complete", in: second.lines)
        XCTAssertEqual(complete["status"] as? String, "nothing_to_copy")
    }

    // AGENTS-INVARIANT: 8
    @MainActor
    func testRevertProgrammaticEmptyDestDoesNotResolveToCWD() async throws {
        let receiptURL = temporaryDirectory.appendingPathComponent("audit_receipt_test.json")
        try Data(#"{"schemaVersion":3,"status":"COMPLETED","transfers":[]}"#.utf8).write(to: receiptURL)

        let options = CLIOptions(
            destinationPath: "",
            revertReceiptPath: receiptURL.path
        )
        do {
            _ = try await ChronoframeCLI.run(options: options, output: { _ in })
            XCTFail("Expected CLIError.usage for empty --dest on --revert")
        } catch let error as CLIError {
            guard case .usage = error else {
                XCTFail("Expected CLIError.usage, got \(error)")
                return
            }
        }
    }

    // AGENTS-INVARIANT: 19
    // AGENTS-INVARIANT: 21
    @MainActor
    func testRebuildCacheDoesNotClearCacheWhenDestinationIsLockedOrOverlapsSource() async throws {
        let source = try makeDirectory("source")
        let destination = try makeDirectory("destination")
        try writeFile(source.appendingPathComponent("IMG_1.jpg"), contents: "photo")
        let dbURL = destination.appendingPathComponent(".organize_cache.db")

        // Seed a cache entry we can inspect afterwards.
        try withDatabase(at: dbURL) { db in
            try db.saveCacheRecords([
                FileCacheRecord(
                    namespace: .destination,
                    path: destination.appendingPathComponent("existing.jpg").path,
                    identity: FileIdentity(size: 5, digest: "deadbeef"),
                    size: 5,
                    modificationTime: 100
                ),
            ])
        }

        // Case 1: Destination is locked by another process/operation (INV-19).
        let lockLease = try DestinationOperationLock.acquire(
            destinationRoot: destination,
            surface: "test",
            operation: "competing"
        )
        let lockedExit = await ChronoframeCLI.run(
            arguments: ["--source", source.path, "--dest", destination.path, "--dry-run", "--rebuild-cache"],
            output: { _ in }
        )
        lockLease.release()

        XCTAssertNotEqual(lockedExit, 0, "CLI must fail when destination is locked")
        let remainingAfterLock = try withDatabase(at: dbURL) { try $0.cacheRecordCount(namespace: .destination) }
        XCTAssertEqual(
            remainingAfterLock,
            1,
            "--rebuild-cache must NOT mutate .organize_cache.db before acquiring DestinationOperationLock"
        )

        // Case 2: Source overlaps destination (INV-21).
        let overlappingSource = destination.appendingPathComponent("inside", isDirectory: true)
        try FileManager.default.createDirectory(at: overlappingSource, withIntermediateDirectories: true)
        let overlapExit = await ChronoframeCLI.run(
            arguments: ["--source", overlappingSource.path, "--dest", destination.path, "--dry-run", "--rebuild-cache"],
            output: { _ in }
        )

        XCTAssertNotEqual(overlapExit, 0, "CLI must reject overlapping source/destination")
        let remainingAfterOverlap = try withDatabase(at: dbURL) { try $0.cacheRecordCount(namespace: .destination) }
        XCTAssertEqual(
            remainingAfterOverlap,
            1,
            "--rebuild-cache must NOT mutate .organize_cache.db when source overlaps destination"
        )
    }

    // AGENTS-INVARIANT: 19
    @MainActor
    func testJSONEventEncodingFailureStopsTheRunAndStillReleasesTheLock() async throws {
        let savedFactory = ChronoframeCLI.engineFactory
        let savedEncoder = ChronoframeCLI.jsonEventLine
        addTeardownBlock {
            Task { @MainActor in
                ChronoframeCLI.engineFactory = savedFactory
                ChronoframeCLI.jsonEventLine = savedEncoder
            }
        }

        let source = try makeDirectory("encode-fail-src")
        let destination = try makeDirectory("encode-fail-dst")
        let fileCount = 6
        for index in 0..<fileCount {
            try writeFile(
                source.appendingPathComponent("IMG_20240501_12000\(index).jpg"),
                contents: "photo-bytes-\(index)"
            )
        }

        let encoderThrew = DispatchSemaphore(value: 0)
        ChronoframeCLI.jsonEventLine = { _ in
            encoderThrew.signal()
            throw CLIError.usage("event could not be encoded")
        }
        let renames = LineRecorder()
        ChronoframeCLI.engineFactory = { authorizer, profiles in
            var transferExecutor = TransferExecutor()
            transferExecutor.exclusiveRename = { src, dst in
                if renames.lines.isEmpty {
                    // Hold the first copy until the consumer has failed, then give the
                    // CLI time to react before the worker looks for its next file.
                    _ = encoderThrew.wait(timeout: .now() + 5)
                    Thread.sleep(forTimeInterval: 0.3)
                }
                renames.append(dst)
                return TransferExecutor.systemExclusiveRename(from: src, to: dst)
            }
            return SwiftOrganizerEngine(
                authorizer: authorizer,
                profilesRepository: profiles,
                transferExecutor: transferExecutor
            )
        }

        do {
            _ = try await ChronoframeCLI.run(
                options: CLIOptions(
                    sourcePath: source.path,
                    destinationPath: destination.path,
                    workerCount: 1,
                    assumeYes: true,
                    jsonOutput: true
                ),
                output: { _ in }
            )
            XCTFail("An event that cannot be written must fail the command")
        } catch {}

        XCTAssertLessThan(
            renames.lines.count, fileCount,
            "Once the consumer fails, the engine must be cancelled instead of copying every file unobserved"
        )
        let lease = try DestinationOperationLock.acquire(
            destinationRoot: destination,
            surface: "test",
            operation: "after-encode-failure"
        )
        lease.release()
    }

    // AGENTS-INVARIANT: 19
    @MainActor
    func testCancelledCLITransferAndRevertHoldLockUntilEngineWorkersFinish() async throws {
        let savedFactory = ChronoframeCLI.engineFactory
        addTeardownBlock {
            Task { @MainActor in ChronoframeCLI.engineFactory = savedFactory }
        }

        // 1. Transfer cancellation
        let source = try makeDirectory("cancel-src")
        let destination = try makeDirectory("cancel-dst")
        try writeFile(source.appendingPathComponent("IMG_20240501_120000.jpg"), contents: "photo-bytes")

        let enteredCopy = DispatchSemaphore(value: 0)
        let allowCopyToFinish = DispatchSemaphore(value: 0)
        ChronoframeCLI.engineFactory = { authorizer, profiles in
            var transferExecutor = TransferExecutor()
            transferExecutor.exclusiveRename = { src, dst in
                enteredCopy.signal()
                allowCopyToFinish.wait()
                return TransferExecutor.systemExclusiveRename(from: src, to: dst)
            }
            return SwiftOrganizerEngine(
                authorizer: authorizer,
                profilesRepository: profiles,
                transferExecutor: transferExecutor
            )
        }

        let transferTask = Task { @MainActor in
            try await ChronoframeCLI.run(
                options: CLIOptions(
                    sourcePath: source.path,
                    destinationPath: destination.path,
                    workerCount: 1,
                    assumeYes: true
                ),
                output: { _ in }
            )
        }

        let didEnterCopy: Bool = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: enteredCopy.wait(timeout: .now() + 5) == .success)
            }
        }
        XCTAssertTrue(didEnterCopy, "Transfer worker should have entered exclusiveRename")

        transferTask.cancel()
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertThrowsError(
            try DestinationOperationLock.acquire(
                destinationRoot: destination,
                surface: "test",
                operation: "competing"
            ),
            "CLI must NOT release DestinationOperationLock while cancelled transfer workers are still running"
        )

        allowCopyToFinish.signal()
        _ = try? await transferTask.value

        let leaseAfterTransfer = try DestinationOperationLock.acquire(
            destinationRoot: destination,
            surface: "test",
            operation: "after-cancel"
        )
        leaseAfterTransfer.release()

        // 2. Revert cancellation
        let logs = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        let receiptURL = try XCTUnwrap(
            try FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix("audit_receipt_") && $0.pathExtension == "json" }
        )

        let enteredRevert = DispatchSemaphore(value: 0)
        let allowRevertToFinish = DispatchSemaphore(value: 0)
        let signalledOnce = LineRecorder()
        ChronoframeCLI.engineFactory = { authorizer, profiles in
            var revertExecutor = RevertExecutor()
            revertExecutor._boundaryPathResolver = { url in
                if signalledOnce.lines.isEmpty {
                    signalledOnce.append("entered")
                    enteredRevert.signal()
                    allowRevertToFinish.wait()
                }
                return SafePathContainment.resolvedPath(for: url, treatAsDirectory: false)
            }
            return SwiftOrganizerEngine(
                authorizer: authorizer,
                profilesRepository: profiles,
                revertExecutor: revertExecutor
            )
        }

        let revertTask = Task { @MainActor in
            try await ChronoframeCLI.run(
                options: CLIOptions(
                    destinationPath: destination.path,
                    revertReceiptPath: receiptURL.path
                ),
                output: { _ in }
            )
        }

        let didEnterRevert: Bool = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: enteredRevert.wait(timeout: .now() + 5) == .success)
            }
        }
        XCTAssertTrue(didEnterRevert, "Revert worker should have entered revertExecutor")

        revertTask.cancel()
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertThrowsError(
            try DestinationOperationLock.acquire(
                destinationRoot: destination,
                surface: "test",
                operation: "competing-revert"
            ),
            "CLI must NOT release DestinationOperationLock while cancelled revert workers are still running"
        )

        allowRevertToFinish.signal()
        _ = try? await revertTask.value

        let leaseAfterRevert = try DestinationOperationLock.acquire(
            destinationRoot: destination,
            surface: "test",
            operation: "after-revert-cancel"
        )
        leaseAfterRevert.release()
    }

    // AGENTS-INVARIANT: 19
    @MainActor
    func testDeclinedTransferPromptAfterRebuildCacheReleasesLockCleanly() async throws {
        let source = try makeDirectory("declined-src")
        let destination = try makeDirectory("declined-dst")
        try writeFile(source.appendingPathComponent("IMG_20240501_120000.jpg"), contents: "photo")

        let exitCode = await ChronoframeCLI.run(
            arguments: ["--source", source.path, "--dest", destination.path, "--rebuild-cache"],
            output: { _ in },
            input: { "n" }
        )

        XCTAssertEqual(exitCode, 3, "Declining interactive confirmation must exit 3 (.cancelled)")
        let leaseAfterDecline = try DestinationOperationLock.acquire(
            destinationRoot: destination,
            surface: "test",
            operation: "after-decline"
        )
        leaseAfterDecline.release()
    }

    private func makeDirectory(_ name: String) throws -> URL {
        let url = temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeFile(_ url: URL, contents: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    private func lastJSONPayload(ofType type: String, in lines: [String]) throws -> [String: Any] {
        let payloads = try lines.map { line -> [String: Any] in
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        }
        return try XCTUnwrap(payloads.last { $0["type"] as? String == type })
    }

    private func withDatabase<T>(at url: URL, _ body: (OrganizerDatabase) throws -> T) throws -> T {
        let database = try OrganizerDatabase(url: url)
        defer { database.close() }
        return try body(database)
    }

    private func resolvedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}

private final class LineRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var lines: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ line: String) {
        lock.lock()
        storage.append(line)
        lock.unlock()
    }
}
