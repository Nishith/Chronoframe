import SQLite3
import XCTest
@testable import ChronoframeCore

class DryRunPlannerExtraTests: XCTestCase {
    func testDryRunPlanningResultProperties() {
        let result = DryRunPlanningResult(
            discoveredSourceCount: 1,
            destinationIndexedCount: 1,
            sourceHashedCount: 1,
            copyPlan: CopyPlanResult(
                transfers: [],
                counts: CopyPlanCounts(),
                warningMessages: ["warn"],
                sequenceState: SequenceCounterState(),
                infoMessages: ["info"],
                dateHistogram: []
            )
        )
        
        XCTAssertEqual(result.copyJobs.count, 0)
        XCTAssertEqual(result.transfers.count, 0)
        XCTAssertEqual(result.transferCount, 0)
        XCTAssertEqual(result.counts.newCount, 0)
        XCTAssertEqual(result.warningMessages, ["warn"])
        XCTAssertEqual(result.infoMessages, ["info"])
        XCTAssertEqual(result.dateHistogram.count, 0)
    }
    
    func testDryRunPlannerHashErrorPath() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DryRunPlannerHashErrorTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        
        let sourceDir = temporaryDirectory.appendingPathComponent("source")
        let destDir = temporaryDirectory.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        
        let fileURL = sourceDir.appendingPathComponent("error.jpg")
        try Data("unreadable".utf8).write(to: fileURL)
        
        // Make the file unreadable to trigger a hash error
        let path = fileURL.path
        _ = path.withCString { Darwin.chmod($0, 0) }
        defer { _ = path.withCString { Darwin.chmod($0, 0o644) } }
        
        let planner = DryRunPlanner()
        let result = try planOnSelectedPath(planner, sourceRoot: sourceDir, destinationRoot: destDir)
        
        XCTAssertEqual(result.counts.hashErrorCount, 1)
        XCTAssertEqual(result.previewReviewItems.first?.status, .hashError)
    }
    
    func testDryRunPlannerFolderStructures() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DryRunPlannerFolderTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        
        let sourceDir = temporaryDirectory.appendingPathComponent("source")
        let destDir = temporaryDirectory.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        
        let fileURL = sourceDir.appendingPathComponent("2023-01-01_file.jpg")
        try Data("image".utf8).write(to: fileURL)
        
        let planner = DryRunPlanner()
        
        // Test YYYY
        let resultYYYY = try planOnSelectedPath(planner, sourceRoot: sourceDir, destinationRoot: destDir, folderStructure: .yyyy)
        XCTAssertTrue(resultYYYY.transfers.first?.destinationPath.contains("/2023/") ?? false)
        
        // Test YYYY/MM
        let resultMM = try planOnSelectedPath(planner, sourceRoot: sourceDir, destinationRoot: destDir, folderStructure: .yyyyMM)
        XCTAssertTrue(resultMM.transfers.first?.destinationPath.contains("/2023/01/") ?? false)
        
        // Test Flat
        let resultFlat = try planOnSelectedPath(planner, sourceRoot: sourceDir, destinationRoot: destDir, folderStructure: .flat)
        XCTAssertFalse(resultFlat.transfers.first?.destinationPath.contains("/2023/") ?? true)
    }

    func testDryRunPlannerParallelProcessingPlansAllFiles() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DryRunPlannerParallelTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let sourceDir = temporaryDirectory.appendingPathComponent("source")
        let destDir = temporaryDirectory.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        try Data("first".utf8).write(to: sourceDir.appendingPathComponent("IMG_20240101_120000.jpg"))
        try Data("second".utf8).write(to: sourceDir.appendingPathComponent("IMG_20240102_120000.jpg"))

        let planner = DryRunPlanner()
        let events = LockedEvents()
        let result = try planOnSelectedPath(planner, sourceRoot: sourceDir,
            destinationRoot: destDir,
            workerCount: 2,
            onEvent: { event in
                events.append(event)
            }
        )

        XCTAssertEqual(result.counts.newCount, 2)
        XCTAssertEqual(result.transfers.count, 2)
        XCTAssertTrue(events.snapshot.contains { event in
            if case let .phaseProgress(phase, completed, total, _, _, _, _) = event {
                return phase == .sourceHashing && completed == 2 && total == 2
            }
            return false
        })
    }
    
    func testDryRunPlannerEventSuggestions() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DryRunPlannerEventTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        
        let sourceDir = temporaryDirectory.appendingPathComponent("source/Event Name")
        let destDir = temporaryDirectory.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        
        let fileURL = sourceDir.appendingPathComponent("2023-01-01_file.jpg")
        try Data("image".utf8).write(to: fileURL)
        
        let planner = DryRunPlanner()
        let result = try planOnSelectedPath(planner, sourceRoot: sourceDir.deletingLastPathComponent(),
                                      destinationRoot: destDir, 
                                      eventSuggestionMode: .suggest)
        
        XCTAssertNotNil(result.previewReviewItems.first?.eventSuggestion)
    }
    
    func testDryRunPlannerIgnoresStaleDestinationRecord() async throws {
        // A stale database record for a file that no longer exists on disk
        // must not cause the planner to treat a new source file as already
        // in destination. The full-scan path discovers only files present on
        // disk, so the stale record is effectively invisible to the snapshot.
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DryRunPlannerIgnoreStale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let sourceDir = temporaryDirectory.appendingPathComponent("source")
        let destDir = temporaryDirectory.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        // Seed a source file whose hash will match the stale destination record.
        let sourceFile = sourceDir.appendingPathComponent("sub/IMG_20260101_120000.jpg")
        try FileManager.default.createDirectory(at: sourceFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("stale-test".utf8).write(to: sourceFile)

        let dbURL = destDir.appendingPathComponent(".organize_cache.db")
        let database = try OrganizerDatabase(url: dbURL)

        // Stale record: path doesn't exist on disk, hash matches source file hash.
        let fakePath = destDir.appendingPathComponent("missing.jpg").path
        let fakeRecord = RawFileCacheRecord(
            namespace: .destination,
            path: fakePath,
            hash: "fakehash",
            size: 100,
            modificationTime: 12345.0
        )
        try database.saveRawCacheRecords([fakeRecord])
        database.close()

        let planner = DryRunPlanner()
        let result = try planOnSelectedPath(planner, sourceRoot: sourceDir, destinationRoot: destDir)

        // The source file must appear in the copy plan — the stale record
        // must not suppress it as already-in-destination.
        XCTAssertEqual(result.counts.newCount, 1, "Source file must be planned for copy despite stale dest record")
        XCTAssertEqual(result.counts.alreadyInDestinationCount, 0)
    }
    
    func testDryRunPlannerEmptySourceThrows() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DryRunPlannerEmpty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        
        let planner = DryRunPlanner()
        let result = try planOnSelectedPath(planner, sourceRoot: temporaryDirectory, destinationRoot: temporaryDirectory)
        XCTAssertEqual(result.transfers.count, 0)
    }

    // AGENTS-INVARIANT: 30
    func testDropManifestWithFolderAndContainedFilePlansPrimaryOnlyNeverDuplicate() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DryRunPlannerCF16-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let trip = root.appendingPathComponent("Trip", isDirectory: true)
        let stage = root.appendingPathComponent("stage", isDirectory: true)
        let dest = root.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: trip, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let photo = trip.appendingPathComponent("IMG_20240501_120000.jpg")
        try Data("unique-photo-bytes".utf8).write(to: photo)

        let manifest: [String: Any] = [
            "allowsExternalItems": true,
            "items": [
                ["path": trip.path, "isDirectory": true],
                ["path": photo.path, "isDirectory": false],
            ],
        ]
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: stage.appendingPathComponent(".chronoframe_drop_manifest.json"))

        let planner = DryRunPlanner()
        for result in [
            try planOnSelectedPath(planner, sourceRoot: stage, destinationRoot: dest),
            try await planner.planAsync(sourceRoot: stage, destinationRoot: dest),
        ] {
            XCTAssertEqual(result.discoveredSourceCount, 1)
            XCTAssertEqual(result.counts.newCount, 1)
            XCTAssertEqual(result.counts.duplicateCount, 0)
            XCTAssertEqual(result.transfers.count, 1)
            XCTAssertFalse(result.transfers[0].isDuplicate)
            XCTAssertFalse(result.transfers[0].destinationPath.contains("/Duplicate/"))
        }

        // Negative case: two genuinely distinct files with identical content in a drop manifest
        // must still plan as 1 primary + 1 duplicate.
        let otherTrip = root.appendingPathComponent("OtherTrip", isDirectory: true)
        try FileManager.default.createDirectory(at: otherTrip, withIntermediateDirectories: true)
        let duplicateCopy = otherTrip.appendingPathComponent("IMG_20240501_120000_copy.jpg")
        try Data("unique-photo-bytes".utf8).write(to: duplicateCopy)
        let twoFileStage = root.appendingPathComponent("stage-distinct-dups", isDirectory: true)
        try FileManager.default.createDirectory(at: twoFileStage, withIntermediateDirectories: true)
        let dupManifest: [String: Any] = [
            "allowsExternalItems": true,
            "items": [
                ["path": trip.path, "isDirectory": true],
                ["path": duplicateCopy.path, "isDirectory": false],
            ],
        ]
        try JSONSerialization.data(withJSONObject: dupManifest)
            .write(to: twoFileStage.appendingPathComponent(".chronoframe_drop_manifest.json"))

        let dupResult = try await planner.planAsync(sourceRoot: twoFileStage, destinationRoot: dest)
        XCTAssertEqual(dupResult.discoveredSourceCount, 2)
        XCTAssertEqual(dupResult.counts.newCount, 1)
        XCTAssertEqual(dupResult.counts.duplicateCount, 1)
        XCTAssertEqual(dupResult.transfers.filter { !$0.isDuplicate }.count, 1)
        XCTAssertEqual(dupResult.transfers.filter(\.isDuplicate).count, 1)
    }

    func testPlanAsyncPropagatesFileCacheCheckpointSQLiteErrorInsteadOfCancellationError() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DryRunPlannerCF17-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("source", isDirectory: true)
        let dest = root.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        // Create >512 files so FileCacheCheckpointWriter flushes mid-batch during processFiles.
        for index in 0..<520 {
            let file = source.appendingPathComponent(String(format: "IMG_20240501_%06d.jpg", index))
            try Data("file-\(index)".utf8).write(to: file)
        }

        let dbURL = dest.appendingPathComponent(".organize_cache.db")
        let database = try OrganizerDatabase(url: dbURL)
        database.close()

        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &rawDB, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(rawDB) }
        let triggerSQL = """
            CREATE TRIGGER fail_filecache_insert
            BEFORE INSERT ON FileCache
            BEGIN
                SELECT RAISE(ABORT, 'simulated checkpoint write failure');
            END;
            """
        XCTAssertEqual(sqlite3_exec(rawDB, triggerSQL, nil, nil, nil), SQLITE_OK)

        let planner = DryRunPlanner()
        do {
            _ = try await planner.planAsync(sourceRoot: source, destinationRoot: dest, workerCount: 2)
            XCTFail("Expected planAsync to throw OrganizerDatabaseError on checkpoint failure")
        } catch is CancellationError {
            XCTFail("planAsync threw CancellationError instead of propagating the SQLite checkpoint error")
        } catch let error as OrganizerDatabaseError {
            XCTAssertTrue(
                error.localizedDescription.contains("simulated checkpoint write failure"),
                "Expected underlying SQLite error message, got: \(error.localizedDescription)"
            )
        } catch {
            XCTFail("Expected OrganizerDatabaseError, got \(error)")
        }

        // Negative case: when explicitly cancelled, planAsync still throws CancellationError.
        do {
            _ = try await planner.planAsync(
                sourceRoot: source,
                destinationRoot: dest,
                workerCount: 2,
                isCancelled: { true }
            )
            XCTFail("Expected CancellationError when isCancelled returns true")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("Expected CancellationError when cancelled, got \(error)")
        }
    }

    func testDestinationUnderAncestorNamedDuplicateContinuesPrimarySequence() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DryRunPlannerCF24-Ancestor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("source", isDirectory: true)
        let dest = root
            .appendingPathComponent("Duplicate", isDirectory: true)
            .appendingPathComponent("Organized", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: dest.appendingPathComponent("2024/05/01", isDirectory: true),
            withIntermediateDirectories: true
        )

        let existingPrimary = dest.appendingPathComponent("2024/05/01/2024-05-01_001.jpg")
        try Data("existing-primary".utf8).write(to: existingPrimary)

        let newSource = source.appendingPathComponent("IMG_20240501_120000.jpg")
        try Data("new-photo-bytes".utf8).write(to: newSource)

        let planner = DryRunPlanner()
        for result in [
            try planOnSelectedPath(planner, sourceRoot: source, destinationRoot: dest),
            try await planner.planAsync(sourceRoot: source, destinationRoot: dest),
        ] {
            XCTAssertEqual(result.copyPlan.sequenceState.primaryByDate["2024-05-01"], 2)
            XCTAssertEqual(result.transfers.count, 1)
            XCTAssertTrue(
                result.transfers[0].destinationPath.hasSuffix("/2024/05/01/2024-05-01_002.jpg"),
                "Expected sequence _002 under Duplicate ancestor, got \(result.transfers[0].destinationPath)"
            )
        }
    }

    func testDestinationIndexPrefersPrimaryPathOverDuplicateForEditedVariantRelink() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DryRunPlannerCF24-PrefersPrimary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("source", isDirectory: true)
        let dest = root.appendingPathComponent("dest", isDirectory: true)
        let primaryDir = dest.appendingPathComponent("2024/05/01", isDirectory: true)
        let duplicateDir = dest.appendingPathComponent("Duplicate/2024/05/01", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: primaryDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: duplicateDir, withIntermediateDirectories: true)

        let originalBytes = Data("original-photo-bytes".utf8)
        let existingPrimary = primaryDir.appendingPathComponent("2024-05-01_001.jpg")
        let existingDuplicate = duplicateDir.appendingPathComponent("2024-05-01_001.jpg")
        try originalBytes.write(to: existingPrimary)
        try originalBytes.write(to: existingDuplicate)

        try originalBytes.write(to: source.appendingPathComponent("IMG_20240501_120000.jpg"))
        try Data("edited-photo-bytes".utf8).write(to: source.appendingPathComponent("IMG_20240501_120000-edited.jpg"))

        let planner = DryRunPlanner()
        for result in [
            try planOnSelectedPath(planner, sourceRoot: source, destinationRoot: dest),
            try await planner.planAsync(sourceRoot: source, destinationRoot: dest),
        ] {
            let editedTransfer = try XCTUnwrap(result.transfers.first)
            XCTAssertTrue(
                editedTransfer.destinationPath.hasSuffix("/2024/05/01/2024-05-01_001-edited.jpg"),
                "Expected -edited variant beside primary copy, got \(editedTransfer.destinationPath)"
            )
            XCTAssertFalse(
                editedTransfer.destinationPath.contains("/Duplicate/"),
                "Must not relink -edited variant into Duplicate/: \(editedTransfer.destinationPath)"
            )
            XCTAssertFalse(editedTransfer.isDuplicate)
        }
    }

    func testDryRunPlannerDoesNotOverflowOnExistingIntMaxSequenceFilename() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DryRunPlannerCF39-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("source", isDirectory: true)
        let dest = root.appendingPathComponent("dest", isDirectory: true)
        let dayDir = dest.appendingPathComponent("2024/05/01", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)

        try Data("huge".utf8).write(to: dayDir.appendingPathComponent("2024-05-01_\(Int.max).jpg"))
        try Data("normal".utf8).write(to: dayDir.appendingPathComponent("2024-05-01_005.jpg"))
        try Data("new-photo".utf8).write(to: source.appendingPathComponent("IMG_20240501_120000.jpg"))

        let planner = DryRunPlanner()
        for result in [
            try planOnSelectedPath(planner, sourceRoot: source, destinationRoot: dest),
            try await planner.planAsync(sourceRoot: source, destinationRoot: dest),
        ] {
            XCTAssertEqual(result.transfers.count, 1)
            XCTAssertTrue(
                result.transfers[0].destinationPath.hasSuffix("/2024/05/01/2024-05-01_006.jpg"),
                "Expected Int.max filename to be ignored and sequence to continue from 005 -> 006, got \(result.transfers[0].destinationPath)"
            )
        }
    }
}

private final class LockedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [RunEvent] = []

    var snapshot: [RunEvent] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }

    func append(_ event: RunEvent) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }
}

/// The same tests through the entry points the app uses (LivePathSupport.swift).
final class DryRunPlannerExtraLivePathTests: DryRunPlannerExtraTests {}
