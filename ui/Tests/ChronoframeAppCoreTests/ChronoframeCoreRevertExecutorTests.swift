import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

final class ChronoframeCoreRevertExecutorTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeCoreRevertExecutorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    // MARK: - Receipt decoding

    func testLoadReceiptDecodesChronoframeAuditReceiptFormat() throws {
        let receiptURL = temporaryDirectoryURL.appendingPathComponent("audit_receipt_test.json")
        let json = """
        {
            "timestamp": "2026-04-24T10:00:00.000000",
            "total_jobs": 2,
            "status": "COMPLETED",
            "transfers": [
                { "source": "/src/a.jpg", "dest": "/dst/2024/05/a.jpg", "hash": "5_abc123" },
                { "source": "/src/b.mov", "dest": "/dst/2024/05/b.mov", "hash": "10_def456" }
            ]
        }
        """
        try Data(json.utf8).write(to: receiptURL)

        let receipt = try RevertExecutor().loadReceipt(at: receiptURL)

        XCTAssertEqual(receipt.timestamp, "2026-04-24T10:00:00.000000")
        XCTAssertEqual(receipt.totalJobs, 2)
        XCTAssertEqual(receipt.status, "COMPLETED")
        XCTAssertEqual(receipt.transfers.count, 2)
        XCTAssertEqual(receipt.transfers[0].source, "/src/a.jpg")
        XCTAssertEqual(receipt.transfers[0].dest, "/dst/2024/05/a.jpg")
        XCTAssertEqual(receipt.transfers[0].hash, "5_abc123")
        XCTAssertEqual(receipt.transfers[1].hash, "10_def456")
    }

    func testLoadReceiptToleratesMissingOptionalFields() throws {
        let receiptURL = temporaryDirectoryURL.appendingPathComponent("audit_receipt_minimal.json")
        try Data(#"{"transfers":[]}"#.utf8).write(to: receiptURL)

        let receipt = try RevertExecutor().loadReceipt(at: receiptURL)

        XCTAssertNil(receipt.timestamp)
        XCTAssertNil(receipt.totalJobs)
        XCTAssertNil(receipt.status)
        XCTAssertEqual(receipt.transfers.count, 0)
    }

    func testLoadReceiptThrowsForMissingFile() {
        let missingURL = temporaryDirectoryURL.appendingPathComponent("does_not_exist.json")

        XCTAssertThrowsError(try RevertExecutor().loadReceipt(at: missingURL)) { error in
            guard case let RevertExecutorError.receiptNotFound(path) = error else {
                XCTFail("Expected receiptNotFound, got \(error)")
                return
            }
            XCTAssertEqual(path, missingURL.path)
        }
    }

    func testLoadReceiptThrowsForMalformedJSON() throws {
        let receiptURL = temporaryDirectoryURL.appendingPathComponent("bad.json")
        try Data("{not valid json".utf8).write(to: receiptURL)

        XCTAssertThrowsError(try RevertExecutor().loadReceipt(at: receiptURL)) { error in
            guard case RevertExecutorError.invalidReceipt = error else {
                XCTFail("Expected invalidReceipt, got \(error)")
                return
            }
        }
    }

    func testLoadReceiptThrowsUnreadableReceiptWhenPathIsDirectory() throws {
        let directoryURL = temporaryDirectoryURL.appendingPathComponent("receipt-directory", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        XCTAssertThrowsError(try RevertExecutor().loadReceipt(at: directoryURL)) { error in
            guard case let RevertExecutorError.receiptUnreadable(path, reason) = error else {
                XCTFail("Expected receiptUnreadable, got \(error)")
                return
            }
            XCTAssertEqual(path, directoryURL.path)
            XCTAssertFalse(reason.isEmpty)
        }
    }

    func testErrorDescriptionsAreUserFacing() {
        XCTAssertTrue(
            RevertExecutorError.receiptNotFound(path: "/missing").errorDescription?
                .contains("could not be found") == true
        )
        XCTAssertTrue(
            RevertExecutorError.invalidReceipt(reason: "bad json").errorDescription?
                .contains("could not read this undo receipt") == true
        )
        XCTAssertTrue(
            RevertExecutorError.receiptUnreadable(path: "/receipt.json", reason: "permission denied").errorDescription?
                .contains("could not open this undo receipt") == true
        )
    }

    // MARK: - Corrupt-receipt quarantine

    func testQuarantineRenamesCorruptReceiptStrippingJSONExtension() throws {
        let receiptURL = temporaryDirectoryURL.appendingPathComponent("audit_receipt_20260413.json")
        try Data("{not valid json".utf8).write(to: receiptURL)

        let quarantined = RevertExecutor().quarantineCorruptReceipt(at: receiptURL)

        XCTAssertNotNil(quarantined)
        XCTAssertEqual(quarantined?.lastPathComponent, "audit_receipt_20260413.corrupt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: receiptURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: quarantined!.path))
        XCTAssertEqual(quarantined?.pathExtension, "corrupt")
    }

    func testQuarantinePreservesOriginalContentForDiagnostics() throws {
        let receiptURL = temporaryDirectoryURL.appendingPathComponent("audit_receipt_diag.json")
        let originalBytes = Data("{truncated...".utf8)
        try originalBytes.write(to: receiptURL)

        let quarantined = try XCTUnwrap(RevertExecutor().quarantineCorruptReceipt(at: receiptURL))

        XCTAssertEqual(try Data(contentsOf: quarantined), originalBytes)
    }

    func testQuarantineReturnsNilWhenSourceMissing() {
        let missingURL = temporaryDirectoryURL.appendingPathComponent("does_not_exist.json")
        XCTAssertNil(RevertExecutor().quarantineCorruptReceipt(at: missingURL))
    }

    // MARK: - TOCTOU: inode-mismatch safety net

    func testSafeRevertRefusesWhenDirectoryEntryIsSwappedAfterHash() throws {
        // Realistic crafted scenario: the destination file is hashed via its
        // open fd, then before unlinkat fires, an attacker (simulated by the
        // post-open race hook) replaces the directory entry by removing the
        // original and creating a new file with the same name but different
        // inode. The fd-held hash still matches the receipt, but the
        // directory entry's inode no longer matches the fd. The unlink must
        // be refused.
        let sourcePath = "/src/photo.jpg"
        let destURL = temporaryDirectoryURL.appendingPathComponent("victim.jpg")
        let originalContent = Data("original bytes that hash to a known value".utf8)
        try originalContent.write(to: destURL)

        // Compute the legitimate hash so the receipt matches the open fd.
        let receiptHash = try FileIdentityHasher().hashIdentity(at: destURL).rawValue

        var executor = RevertExecutor()
        executor._postOpenRaceHook = { _, _ in
            // Simulate a swap: delete the entry and recreate it with new
            // content (and therefore a different inode) — but the executor
            // is still holding the original fd via O_NOFOLLOW open.
            try? FileManager.default.removeItem(at: destURL)
            try? Data("imposter content".utf8).write(to: destURL)
        }

        let receipt = RevertReceipt(transfers: [
            RevertReceiptTransfer(source: sourcePath, dest: destURL.path, hash: receiptHash)
        ])
        let issues = Recorder<RunIssue>()

        let result = executor.revert(
            receipt: receipt,
            observer: RevertExecutionObserver(onIssue: { issues.append($0) }),
            destinationBoundary: temporaryDirectoryURL
        )

        XCTAssertEqual(result.revertedCount, 0)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(
            issues.values.first?.message.contains("destination entry that changed during undo") == true,
            "Expected inode-swap refusal, got: \(issues.values.first?.message ?? "<no issue>")"
        )
        // The (swapped-in) imposter file must remain — we refused to touch it.
        XCTAssertTrue(FileManager.default.fileExists(atPath: destURL.path))
    }

    func testSafeRevertSurfacesPosixErrorWhenEntryDisappearsBetweenHashAndUnlink() throws {
        // Hook removes the directory entry after the fd is open. The fd we
        // hashed remains valid (open(2) holds an inode reference), but the
        // subsequent `fstatat` on the basename fails with ENOENT and we
        // surface a clear warning rather than blindly issuing unlinkat.
        let destURL = temporaryDirectoryURL.appendingPathComponent("vanishing.jpg")
        let content = Data("transient content".utf8)
        try content.write(to: destURL)
        let receiptHash = try FileIdentityHasher().hashIdentity(at: destURL).rawValue

        var executor = RevertExecutor()
        executor._postOpenRaceHook = { _, _ in
            try? FileManager.default.removeItem(at: destURL)
        }

        let receipt = RevertReceipt(transfers: [
            RevertReceiptTransfer(source: "/src/v.jpg", dest: destURL.path, hash: receiptHash)
        ])
        let issues = Recorder<RunIssue>()

        let result = executor.revert(
            receipt: receipt,
            observer: RevertExecutionObserver(onIssue: { issues.append($0) }),
            destinationBoundary: temporaryDirectoryURL
        )

        XCTAssertEqual(result.revertedCount, 0)
        XCTAssertEqual(result.skippedCount, 1)
        // Either the fstatat re-stat fails (ENOENT) or the inode mismatch
        // path triggers — both are correct behaviours. Assert we did NOT
        // accidentally unlink anything.
        XCTAssertFalse(FileManager.default.fileExists(atPath: destURL.path))
        XCTAssertTrue(
            (issues.values.first?.message.contains("Could not re-stat") == true) ||
            (issues.values.first?.message.contains("destination entry changed") == true),
            "Got: \(issues.values.first?.message ?? "<no issue>")"
        )
    }

    func testSafeRevertSurfacesUserFacingMessageForUnreadableDestination() throws {
        // A path that exists (passes the pre-check) but cannot be opened by
        // the current process: simulate by chmod 000. Opens with O_NOFOLLOW
        // and gets EACCES, which our safeRevert surfaces with the POSIX
        // strerror text rather than the legacy ELOOP-specific message.
        let destURL = temporaryDirectoryURL.appendingPathComponent("locked.jpg")
        try Data("locked content".utf8).write(to: destURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: destURL.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destURL.path)
        }

        let receipt = RevertReceipt(transfers: [
            RevertReceiptTransfer(source: "/src/locked.jpg", dest: destURL.path, hash: "anything")
        ])
        let issues = Recorder<RunIssue>()

        let result = RevertExecutor().revert(
            receipt: receipt,
            observer: RevertExecutionObserver(onIssue: { issues.append($0) }),
            destinationBoundary: temporaryDirectoryURL
        )

        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(
            issues.values.first?.message.contains("Could not open") == true,
            "Got: \(issues.values.first?.message ?? "<no issue>")"
        )
    }

    // AGENTS-INVARIANT: 15
    func testSafeRevertRefusesSymlinkAtDestination() throws {
        // A symlink at the destination path (rather than the regular file
        // recorded by the receipt) must be refused outright. Opening with
        // O_NOFOLLOW returns ELOOP and we surface a clear warning.
        let targetURL = temporaryDirectoryURL.appendingPathComponent("outside.jpg")
        try Data("victim outside dest".utf8).write(to: targetURL)
        let linkURL = temporaryDirectoryURL.appendingPathComponent("symlink.jpg")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)

        let receipt = RevertReceipt(transfers: [
            RevertReceiptTransfer(source: "/src/symlink.jpg", dest: linkURL.path, hash: "ignored")
        ])
        let issues = Recorder<RunIssue>()

        let result = RevertExecutor().revert(
            receipt: receipt,
            observer: RevertExecutionObserver(onIssue: { issues.append($0) }),
            destinationBoundary: temporaryDirectoryURL
        )

        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(result.revertedCount, 0)
        XCTAssertTrue(
            issues.values.first?.message.contains("symlink") == true,
            "Got: \(issues.values.first?.message ?? "<no issue>")"
        )
        // The symlink and its target must both be untouched.
        XCTAssertTrue(FileManager.default.fileExists(atPath: linkURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetURL.path))
    }

    // MARK: - Quarantine (continued)

    func testQuarantineDisambiguatesWhenDestinationExists() throws {
        let receiptURL = temporaryDirectoryURL.appendingPathComponent("audit_receipt_dup.json")
        let collisionURL = temporaryDirectoryURL.appendingPathComponent("audit_receipt_dup.corrupt")
        try Data("{bad".utf8).write(to: receiptURL)
        try Data("previously quarantined".utf8).write(to: collisionURL)

        let quarantined = try XCTUnwrap(RevertExecutor().quarantineCorruptReceipt(at: receiptURL))

        // Existing collision is preserved, new file gets a timestamp suffix.
        XCTAssertTrue(FileManager.default.fileExists(atPath: collisionURL.path))
        XCTAssertNotEqual(quarantined.path, collisionURL.path)
        XCTAssertTrue(quarantined.lastPathComponent.hasPrefix("audit_receipt_dup.corrupt"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: receiptURL.path))
    }

    // MARK: - Revert behavior

    func testRevertDeletesFilesWhoseHashStillMatches() throws {
        let dstURL = temporaryDirectoryURL.appendingPathComponent("photo.jpg")
        try Data("alpha".utf8).write(to: dstURL)
        let identity = try FileIdentityHasher().hashIdentity(at: dstURL)

        let receipt = RevertReceipt(
            transfers: [
                RevertReceiptTransfer(source: "/src/photo.jpg", dest: dstURL.path, hash: identity.rawValue)
            ]
        )

        let result = RevertExecutor().revert(receipt: receipt, destinationBoundary: temporaryDirectoryURL)

        XCTAssertEqual(result.revertedCount, 1)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(result.missingCount, 0)
        XCTAssertEqual(result.totalTransfers, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dstURL.path))
    }

    func testRevertPreservesFilesWithMismatchedHash() throws {
        let dstURL = temporaryDirectoryURL.appendingPathComponent("modified.jpg")
        try Data("modified content".utf8).write(to: dstURL)

        let receipt = RevertReceipt(
            transfers: [
                RevertReceiptTransfer(
                    source: "/src/modified.jpg",
                    dest: dstURL.path,
                    hash: "5_originalhash" // Will not match current file
                )
            ]
        )

        let issues = Recorder<RunIssue>()
        let observer = RevertExecutionObserver(onIssue: { issues.append($0) })
        let result = RevertExecutor().revert(receipt: receipt, observer: observer, destinationBoundary: temporaryDirectoryURL)

        XCTAssertEqual(result.revertedCount, 0)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(result.missingCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dstURL.path), "Modified file must be preserved")
        XCTAssertEqual(issues.count, 1)
        XCTAssertTrue(issues.values[0].message.contains("Preserved"))
    }

    func testRevertSkipsWhenDestinationCannotBeHashed() throws {
        let directoryURL = temporaryDirectoryURL.appendingPathComponent("directory.jpg", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let receipt = RevertReceipt(
            transfers: [
                RevertReceiptTransfer(
                    source: "/src/directory.jpg",
                    dest: directoryURL.path,
                    hash: "10_anyhash"
                ),
            ]
        )
        let issues = Recorder<RunIssue>()

        let result = RevertExecutor().revert(
            receipt: receipt,
            observer: RevertExecutionObserver(onIssue: { issues.append($0) }),
            destinationBoundary: temporaryDirectoryURL
        )

        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directoryURL.path))
        // The fd-based safe revert path catches non-regular destinations
        // (directories, FIFOs, sockets) via `fstat` before attempting to hash,
        // producing a clearer message than the legacy path.
        XCTAssertTrue(
            issues.values.first?.message.hasPrefix("Undo did not remove a non-regular file") == true,
            "Got: \(issues.values.first?.message ?? "<no issue>")"
        )
    }

    func testRevertCountsMissingFilesSeparatelyButDoesNotFail() throws {
        let receipt = RevertReceipt(
            transfers: [
                RevertReceiptTransfer(
                    source: "/src/gone.jpg",
                    dest: temporaryDirectoryURL.appendingPathComponent("never_existed.jpg").path,
                    hash: "5_anyhash"
                )
            ]
        )

        let result = RevertExecutor().revert(receipt: receipt, destinationBoundary: temporaryDirectoryURL)

        XCTAssertEqual(result.revertedCount, 0)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(result.missingCount, 1)
        XCTAssertEqual(result.totalTransfers, 1)
    }

    func testRevertCleansUpEmptyParentDirectory() throws {
        let nestedDir = temporaryDirectoryURL.appendingPathComponent("2024/05/01", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let dstURL = nestedDir.appendingPathComponent("only.jpg")
        try Data("only".utf8).write(to: dstURL)
        let identity = try FileIdentityHasher().hashIdentity(at: dstURL)

        let receipt = RevertReceipt(
            transfers: [
                RevertReceiptTransfer(source: "/src/only.jpg", dest: dstURL.path, hash: identity.rawValue)
            ]
        )

        _ = RevertExecutor().revert(receipt: receipt, destinationBoundary: temporaryDirectoryURL)

        XCTAssertFalse(FileManager.default.fileExists(atPath: dstURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: nestedDir.path), "Empty parent directory should be removed")
    }

    // MARK: - Emptied folders (chronoframe-planning#120)

    /// Writes a file at `path` under `root` and returns its receipt entry. The
    /// entry names the path as given, so a test can spell it through a link.
    private func copied(_ path: String, under root: URL) throws -> RevertReceiptTransfer {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(path.utf8).write(to: url)
        let identity = try FileIdentityHasher().hashIdentity(at: url)
        return RevertReceiptTransfer(source: "/src/\(url.lastPathComponent)", dest: url.path, hash: identity.rawValue)
    }

    private func exists(_ path: String, under root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    private func isLink(_ path: String, under root: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent(path).path)) != nil
    }

    private func revert(_ transfers: [RevertReceiptTransfer], boundary: URL) -> RevertExecutionResult {
        RevertExecutor().revert(receipt: RevertReceipt(transfers: transfers), destinationBoundary: boundary)
    }

    private func makeLibrary() throws -> URL {
        let library = temporaryDirectoryURL.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        return library
    }

    // AGENTS-INVARIANT: 8
    func testRevertRemovesEveryFolderItEmptiedButNeverTheDestination() throws {
        let library = try makeLibrary()
        let transfers = [
            try copied("2024/03/05/a.jpg", under: library),
            try copied("2024/04/01/b.jpg", under: library),
            try copied("2023/12/31/c.jpg", under: library),
        ]

        let result = revert(transfers, boundary: library)

        XCTAssertEqual(result.revertedCount, 3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.path), [])
        XCTAssertTrue(exists("", under: library), "The destination folder itself stays")
    }

    func testRevertKeepsAFolderThatHoldsAnythingAndItsParents() throws {
        let library = try makeLibrary()
        let transfers = [
            try copied("2024/03/05/a.jpg", under: library),
            try copied("2022/01/02/b.jpg", under: library),
        ]
        try Data("finder".utf8).write(to: library.appendingPathComponent("2024/03/.DS_Store"))
        try Data("mine".utf8).write(to: library.appendingPathComponent("2022/01/notes.txt"))

        let result = revert(transfers, boundary: library)

        XCTAssertEqual(result.revertedCount, 2)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertFalse(exists("2024/03/05", under: library))
        XCTAssertTrue(exists("2024/03/.DS_Store", under: library), "A hidden file counts as content")
        XCTAssertFalse(exists("2022/01/02", under: library))
        XCTAssertTrue(exists("2022/01/notes.txt", under: library))
    }

    // AGENTS-INVARIANT: 8
    func testRevertNeverRemovesOrFollowsALinkedFolder() throws {
        let library = try makeLibrary()
        try FileManager.default.createDirectory(
            at: library.appendingPathComponent("real"), withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: library.appendingPathComponent("link"),
            withDestinationURL: library.appendingPathComponent("real")
        )
        try FileManager.default.createDirectory(
            at: library.appendingPathComponent("other"), withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: library.appendingPathComponent("shortcut"),
            withDestinationURL: library.appendingPathComponent("other")
        )
        let transfers = [
            // A link further up the path, and a link as the file's own folder.
            try copied("link/05/a.jpg", under: library),
            try copied("shortcut/b.jpg", under: library),
        ]

        let result = revert(transfers, boundary: library)

        XCTAssertEqual(result.revertedCount, 2)
        XCTAssertTrue(isLink("link", under: library))
        XCTAssertTrue(exists("real/05", under: library), "Nothing is removed by way of a link")
        XCTAssertTrue(isLink("shortcut", under: library))
        XCTAssertTrue(exists("other", under: library))
    }

    // AGENTS-INVARIANT: 8
    func testRevertRemovesNoFolderByWayOfALinkBackToTheDestination() throws {
        let library = try makeLibrary()
        try FileManager.default.createSymbolicLink(
            at: library.appendingPathComponent("loop"), withDestinationURL: library
        )
        let linkedLibrary = temporaryDirectoryURL.appendingPathComponent("linked-library")
        try FileManager.default.createSymbolicLink(at: linkedLibrary, withDestinationURL: library)

        for boundary in [library, linkedLibrary] {
            let result = revert([try copied("loop/2024/03/c.jpg", under: boundary)], boundary: boundary)

            XCTAssertEqual(result.revertedCount, 1)
            XCTAssertTrue(exists("2024/03", under: library), "Nothing is removed by way of a link")
            XCTAssertTrue(isLink("loop", under: library))
        }
    }

    /// A receipt path that goes up through `..` must not send the folder
    /// cleanup walking forever while the destination lock is held.
    // AGENTS-INVARIANT: 8
    func testRevertOfAPathThroughDotDotReturnsAndRemovesNoFolder() throws {
        let library = try makeLibrary()
        try FileManager.default.createDirectory(
            at: library.appendingPathComponent("x/y"), withIntermediateDirectories: true
        )
        let file = try copied("x/b/c.jpg", under: library)
        let transfers = [
            RevertReceiptTransfer(source: file.source, dest: library.path + "/x/y/../b/c.jpg", hash: file.hash)
        ]

        // Off the test thread, so a cleanup that never ends fails instead of hanging.
        let outcome = Box<RevertExecutionResult?>(nil)
        let returned = expectation(description: "undo returns")
        DispatchQueue.global().async {
            outcome.set(RevertExecutor().revert(
                receipt: RevertReceipt(transfers: transfers), destinationBoundary: library
            ))
            returned.fulfill()
        }
        wait(for: [returned], timeout: 10)

        XCTAssertEqual(outcome.value?.revertedCount, 1)
        XCTAssertFalse(exists("x/b/c.jpg", under: library))
        XCTAssertTrue(exists("x/b", under: library))
        XCTAssertTrue(exists("x/y", under: library))
    }

    // AGENTS-INVARIANT: 8
    func testRevertLeavesFoldersOutsideTheDestinationAlone() throws {
        let library = try makeLibrary()
        let sibling = temporaryDirectoryURL.appendingPathComponent("library-2", isDirectory: true)
        let transfers = [try copied("2024/03/a.jpg", under: sibling)]
        try FileManager.default.createDirectory(
            at: sibling.appendingPathComponent("2024/04"), withIntermediateDirectories: true
        )

        let result = revert(transfers, boundary: library)

        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(exists("2024/03/a.jpg", under: sibling))
        XCTAssertTrue(exists("2024/04", under: sibling))
    }

    /// The person's destination may itself be a link; folders inside it are
    /// still cleared, and neither the link nor its target goes.
    // AGENTS-INVARIANT: 8
    func testRevertThroughALinkedDestinationStopsAtTheDestination() throws {
        let library = try makeLibrary()
        let link = temporaryDirectoryURL.appendingPathComponent("linked-library")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: library)
        let transfers = [try copied("2024/03/05/a.jpg", under: link)]

        let result = revert(transfers, boundary: link)

        XCTAssertEqual(result.revertedCount, 1)
        XCTAssertFalse(exists("2024", under: library))
        XCTAssertTrue(exists("", under: library))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))
    }

    // AGENTS-INVARIANT: 8
    func testSecondUndoThroughLinkedDestinationCountsMissingAfterFolderCleanup() throws {
        let library = try makeLibrary()
        let link = temporaryDirectoryURL.appendingPathComponent("linked-library")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: library)
        let transfers = [try copied("2024/03/05/a.jpg", under: link)]
        XCTAssertEqual(revert(transfers, boundary: link).revertedCount, 1)
        XCTAssertFalse(exists("2024", under: library))

        let second = revert(transfers, boundary: link)
        XCTAssertEqual(second.missingCount, 1)
        XCTAssertEqual(second.skippedCount, 0)
        XCTAssertEqual(second.revertedCount, 0)

        // A link encountered below the boundary must still resolve out of it.
        let outside = temporaryDirectoryURL.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: library.appendingPathComponent("2024"), withDestinationURL: outside)
        let escaped = revert(transfers, boundary: link)
        XCTAssertEqual(escaped.skippedCount, 1)
        XCTAssertEqual(escaped.missingCount, 0)
    }

    /// A folder that can't be read hides whether the copy is there. Through a
    /// linked destination that is still "couldn't be checked", not "outside".
    // AGENTS-INVARIANT: 8
    // AGENTS-INVARIANT: 30
    func testRevertThroughALinkedDestinationReportsAnUnreadableFolderAsUnchecked() throws {
        try XCTSkipIf(geteuid() == 0, "root reads every folder")
        let library = try makeLibrary()
        let link = temporaryDirectoryURL.appendingPathComponent("linked-library")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: library)
        let transfers = [try copied("2024/03/05/a.jpg", under: link)]
        let year = library.appendingPathComponent("2024")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: year.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: year.path) }

        let result = revert(transfers, boundary: link)

        XCTAssertEqual(result.unavailableCount, 1)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(result.missingCount, 0)
        XCTAssertEqual(result.revertedCount, 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: year.path)
        XCTAssertTrue(exists("2024/03/05/a.jpg", under: library))
    }

    /// An unreadable folder reached by a link out of the library stays outside.
    // AGENTS-INVARIANT: 8
    func testRevertStillRefusesAnUnreadableFolderBehindALinkOutOfTheDestination() throws {
        try XCTSkipIf(geteuid() == 0, "root reads every folder")
        let library = try makeLibrary()
        let link = temporaryDirectoryURL.appendingPathComponent("linked-library")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: library)
        let outside = temporaryDirectoryURL.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: library.appendingPathComponent("2024"), withDestinationURL: outside)
        let transfers = [try copied("2024/03/05/a.jpg", under: link)]
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: outside.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outside.path) }

        for boundary in [link, library] {
            let spelled = transfers.map {
                RevertReceiptTransfer(
                    source: $0.source,
                    dest: boundary.appendingPathComponent("2024/03/05/a.jpg").path,
                    hash: $0.hash
                )
            }
            let result = revert(spelled, boundary: boundary)
            XCTAssertEqual(result.skippedCount, 1, boundary.lastPathComponent)
            XCTAssertEqual(result.unavailableCount, 0, boundary.lastPathComponent)
            XCTAssertEqual(result.revertedCount, 0, boundary.lastPathComponent)
        }
    }

    /// Clearing folders must not change how a later entry is counted: through a
    /// linked destination, a missing file stays inside the boundary even
    /// when its parent is gone.
    // AGENTS-INVARIANT: 8
    func testRevertCountsAMissingFileAsMissingWhenItsFolderIsEmptiedThroughALinkedDestination() throws {
        let library = try makeLibrary()
        let link = temporaryDirectoryURL.appendingPathComponent("linked-library")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: library)
        let present = try copied("2024/3/a.jpg", under: link)
        let gone = try copied("2024/x.jpg", under: link)
        try FileManager.default.removeItem(atPath: gone.dest)
        let issues = Recorder<RunIssue>()

        let result = RevertExecutor().revert(
            receipt: RevertReceipt(transfers: [present, gone]),
            observer: RevertExecutionObserver(onIssue: { issues.append($0) }),
            destinationBoundary: link
        )

        XCTAssertEqual(result.revertedCount, 1)
        XCTAssertEqual(result.missingCount, 1)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(issues.values.map(\.message), [])
        XCTAssertFalse(exists("2024", under: library), "Emptied folders still go")
        XCTAssertTrue(exists("", under: library))
        XCTAssertTrue(isLink("linked-library", under: temporaryDirectoryURL))
    }

    // AGENTS-INVARIANT: 8
    func testRevertCancelledPartWayStillClearsTheFoldersItEmptied() throws {
        let library = try makeLibrary()
        let transfers = [
            try copied("2024/03/a.jpg", under: library),
            try copied("2023/12/b.jpg", under: library),
        ]
        let flag = AtomicFlag()

        let result = RevertExecutor().revert(
            receipt: RevertReceipt(transfers: transfers),
            observer: RevertExecutionObserver(onTaskProgress: { _, _ in flag.set(true) }),
            destinationBoundary: library,
            isCancelled: { flag.value }
        )

        XCTAssertEqual(result.revertedCount, 1)
        XCTAssertFalse(exists("2024", under: library))
        XCTAssertTrue(exists("2023/12/b.jpg", under: library))
    }

    func testRevertLeavesNonEmptyParentDirectoryAlone() throws {
        let dir = temporaryDirectoryURL.appendingPathComponent("multi", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dstA = dir.appendingPathComponent("a.jpg")
        let dstB = dir.appendingPathComponent("b.jpg")
        try Data("a".utf8).write(to: dstA)
        try Data("b".utf8).write(to: dstB)
        let identityA = try FileIdentityHasher().hashIdentity(at: dstA)

        let receipt = RevertReceipt(
            transfers: [
                RevertReceiptTransfer(source: "/src/a.jpg", dest: dstA.path, hash: identityA.rawValue)
            ]
        )

        _ = RevertExecutor().revert(receipt: receipt, destinationBoundary: temporaryDirectoryURL)

        XCTAssertFalse(FileManager.default.fileExists(atPath: dstA.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dstB.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
    }

    func testRevertEmitsProgressForRevertedAndSkippedButNotMissing() throws {
        // 1 reverted, 1 skipped, 1 missing. Progress counts only reverted+skipped.
        let revertableURL = temporaryDirectoryURL.appendingPathComponent("ok.jpg")
        try Data("ok".utf8).write(to: revertableURL)
        let okIdentity = try FileIdentityHasher().hashIdentity(at: revertableURL)

        let mismatchURL = temporaryDirectoryURL.appendingPathComponent("mismatch.jpg")
        try Data("xx".utf8).write(to: mismatchURL)

        let receipt = RevertReceipt(
            transfers: [
                RevertReceiptTransfer(source: "/src/ok.jpg", dest: revertableURL.path, hash: okIdentity.rawValue),
                RevertReceiptTransfer(source: "/src/mismatch.jpg", dest: mismatchURL.path, hash: "9_wrong"),
                RevertReceiptTransfer(
                    source: "/src/missing.jpg",
                    dest: temporaryDirectoryURL.appendingPathComponent("absent.jpg").path,
                    hash: "5_irrelevant"
                ),
            ]
        )

        let startTotal = Box<Int>(-1)
        let progressEvents = Recorder<(Int, Int)>()
        let observer = RevertExecutionObserver(
            onTaskStart: { total in startTotal.set(total) },
            onTaskProgress: { completed, total in progressEvents.append((completed, total)) }
        )

        let result = RevertExecutor().revert(receipt: receipt, observer: observer, destinationBoundary: temporaryDirectoryURL)

        XCTAssertEqual(startTotal.value, 3)
        XCTAssertEqual(result.revertedCount, 1)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(result.missingCount, 1)
        // Progress fires twice (reverted + skipped); the missing entry does NOT advance the bar.
        XCTAssertEqual(progressEvents.count, 2)
        XCTAssertEqual(progressEvents.values.last?.0, 2)
        XCTAssertEqual(progressEvents.values.last?.1, 3)
    }

    func testRevertHonorsCancellation() throws {
        let urlA = temporaryDirectoryURL.appendingPathComponent("a.jpg")
        let urlB = temporaryDirectoryURL.appendingPathComponent("b.jpg")
        try Data("a".utf8).write(to: urlA)
        try Data("b".utf8).write(to: urlB)
        let identityA = try FileIdentityHasher().hashIdentity(at: urlA)
        let identityB = try FileIdentityHasher().hashIdentity(at: urlB)

        let receipt = RevertReceipt(
            transfers: [
                RevertReceiptTransfer(source: "/src/a.jpg", dest: urlA.path, hash: identityA.rawValue),
                RevertReceiptTransfer(source: "/src/b.jpg", dest: urlB.path, hash: identityB.rawValue),
            ]
        )

        let flag = AtomicFlag()
        let observer = RevertExecutionObserver(onTaskProgress: { _, _ in flag.set(true) })

        let result = RevertExecutor().revert(
            receipt: receipt,
            observer: observer,
            destinationBoundary: temporaryDirectoryURL,
            isCancelled: { flag.value }
        )

        XCTAssertEqual(result.revertedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: urlA.path))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: urlB.path),
            "Cancellation must stop the loop before the second transfer"
        )
    }

    /// Sendable wrapper so the @Sendable closures in observer + isCancelled
    /// can safely share state without triggering capture-mutation diagnostics.
    private final class AtomicFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var _value = false
        var value: Bool {
            lock.lock(); defer { lock.unlock() }
            return _value
        }
        func set(_ newValue: Bool) {
            lock.lock(); defer { lock.unlock() }
            _value = newValue
        }
    }

    /// Sendable thread-safe append-only collector for observer callbacks.
    private final class Recorder<Element>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Element] = []
        func append(_ value: Element) {
            lock.lock(); defer { lock.unlock() }
            items.append(value)
        }
        var values: [Element] {
            lock.lock(); defer { lock.unlock() }
            return items
        }
        var count: Int { values.count }
    }

    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: T
        init(_ value: T) { self._value = value }
        var value: T {
            lock.lock(); defer { lock.unlock() }
            return _value
        }
        func set(_ newValue: T) {
            lock.lock(); defer { lock.unlock() }
            _value = newValue
        }
    }

    func testRevertHandlesEmptyTransfersList() {
        let result = RevertExecutor().revert(receipt: RevertReceipt(transfers: []), destinationBoundary: temporaryDirectoryURL)

        XCTAssertEqual(result.revertedCount, 0)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(result.missingCount, 0)
        XCTAssertEqual(result.totalTransfers, 0)
    }

    // MARK: - Destination boundary guard

    /// Structural guard for the receipt path-traversal fix: paths outside the
    /// required destinationBoundary must be refused even when the hash matches.
    // AGENTS-INVARIANT: 8
    func testRevertRefusesPathsOutsideDestinationBoundary() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)

        // File that exists outside the destination boundary.
        let outsideURL = temporaryDirectoryURL.appendingPathComponent("outside_tax_return.pdf")
        try Data("important".utf8).write(to: outsideURL)
        let outsideIdentity = try FileIdentityHasher().hashIdentity(at: outsideURL)

        let receipt = RevertReceipt(
            transfers: [
                RevertReceiptTransfer(
                    source: "/dev/null",
                    dest: outsideURL.path,
                    hash: outsideIdentity.rawValue
                )
            ]
        )

        let issues = Recorder<RunIssue>()
        let result = RevertExecutor().revert(
            receipt: receipt,
            observer: RevertExecutionObserver(onIssue: { issues.append($0) }),
            destinationBoundary: destinationRoot
        )

        XCTAssertEqual(result.revertedCount, 0)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: outsideURL.path),
            "File outside the destination boundary must not be deleted, even on hash match"
        )
        XCTAssertTrue(issues.values.first?.message.contains("Undo did not remove a path outside the destination") == true)
    }

    func testRevertWithBoundaryStillRemovesFilesInsideTheBoundary() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(
            at: destinationRoot.appendingPathComponent("2024/05"),
            withIntermediateDirectories: true
        )
        let insideURL = destinationRoot.appendingPathComponent("2024/05/photo.jpg")
        try Data("inside".utf8).write(to: insideURL)
        let identity = try FileIdentityHasher().hashIdentity(at: insideURL)

        let receipt = RevertReceipt(
            transfers: [
                RevertReceiptTransfer(source: "/src/photo.jpg", dest: insideURL.path, hash: identity.rawValue)
            ]
        )

        let result = RevertExecutor().revert(receipt: receipt, destinationBoundary: destinationRoot)

        XCTAssertEqual(result.revertedCount, 1)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: insideURL.path))
    }

    // AGENTS-INVARIANT: 8
    func testRevertRefusesSymlinkEscapedPathInsideDestinationBoundary() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let outsideRoot = temporaryDirectoryURL.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)

        let outsideURL = outsideRoot.appendingPathComponent("photo.jpg")
        try Data("outside".utf8).write(to: outsideURL)
        let linkURL = destinationRoot.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: outsideRoot)
        let escapedReceiptPath = linkURL.appendingPathComponent("photo.jpg")
        let identity = try FileIdentityHasher().hashIdentity(at: escapedReceiptPath)

        let receipt = RevertReceipt(
            transfers: [
                RevertReceiptTransfer(source: "/src/photo.jpg", dest: escapedReceiptPath.path, hash: identity.rawValue),
            ]
        )
        let issues = Recorder<RunIssue>()

        let result = RevertExecutor().revert(
            receipt: receipt,
            observer: RevertExecutionObserver(onIssue: { issues.append($0) }),
            destinationBoundary: destinationRoot
        )

        XCTAssertEqual(result.revertedCount, 0)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideURL.path))
        XCTAssertTrue(issues.values.first?.message.contains("outside the destination") == true)
    }

    /// The boundary is a required argument, so there is no caller that can skip
    /// containment: a hash-matching file next to the destination, including a
    /// sibling whose name merely starts with the destination's name, is refused.
    // AGENTS-INVARIANT: 8
    func testRevertRefusesHashMatchingSiblingOfDestinationRoot() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let siblingRoot = temporaryDirectoryURL.appendingPathComponent("dest-other", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingRoot, withIntermediateDirectories: true)
        let siblingFile = siblingRoot.appendingPathComponent("photo.jpg")
        try Data("sibling".utf8).write(to: siblingFile)
        let identity = try FileIdentityHasher().hashIdentity(at: siblingFile)

        let receipt = RevertReceipt(
            transfers: [
                RevertReceiptTransfer(source: "/src/photo.jpg", dest: siblingFile.path, hash: identity.rawValue)
            ]
        )

        let result = RevertExecutor().revert(receipt: receipt, destinationBoundary: destinationRoot)

        XCTAssertEqual(result.revertedCount, 0)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: siblingFile.path))
    }

    /// Tests the TOCTOU second boundary check path.
    ///
    /// The real attack vector requires a symlink to be swapped between the first
    /// boundary check and `fileManager.removeItem` — a race that's impossible to
    /// provoke reliably in a unit test.  The `_boundaryPathResolver` seam lets us
    /// inject a resolver that returns different values on successive calls, simulating
    /// the race deterministically:
    ///   • Call 1 (pre-hash boundary check) → path appears inside boundary → proceeds
    ///   • Call 2 (post-hash TOCTOU re-check) → path appears outside boundary → skipped
    // AGENTS-INVARIANT: 8
    func testRevertPostHashBoundaryRecheckRefusesSymlinkSwappedPath() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)

        let insideURL = destinationRoot.appendingPathComponent("photo.jpg")
        try Data("inside".utf8).write(to: insideURL)
        let identity = try FileIdentityHasher().hashIdentity(at: insideURL)

        let receipt = RevertReceipt(
            transfers: [
                RevertReceiptTransfer(
                    source: "/src/photo.jpg",
                    dest: insideURL.path,
                    hash: identity.rawValue
                )
            ]
        )

        let boundaryPath = SafePathContainment.resolvedPath(for: destinationRoot, treatAsDirectory: true)
        let outsidePath = temporaryDirectoryURL.appendingPathComponent("outside/photo.jpg").path
        let callCount = AtomicCounter()

        var executor = RevertExecutor()
        executor._boundaryPathResolver = { _ in
            let n = callCount.increment()
            // First call: pre-hash check — return a path inside the boundary so we proceed.
            // Second call: post-hash re-check — return outside to trigger the TOCTOU guard.
            return n == 1 ? (boundaryPath + "/photo.jpg") : outsidePath
        }

        let issues = Recorder<RunIssue>()
        let result = executor.revert(
            receipt: receipt,
            observer: RevertExecutionObserver(onIssue: { issues.append($0) }),
            destinationBoundary: destinationRoot
        )

        XCTAssertEqual(result.revertedCount, 0, "File must NOT be deleted when post-hash re-check fails")
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: insideURL.path),
            "File must be preserved when the TOCTOU re-check detects boundary escape"
        )
        XCTAssertTrue(
            issues.values.first?.message.hasPrefix("Undo did not remove a path outside the destination (post-hash re-check)") == true,
            "Observer must receive the TOCTOU-specific warning message"
        )
    }

    /// Thread-safe integer counter for tracking injection call sequences in tests.
    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var _count = 0
        /// Atomically increment and return the new value.
        func increment() -> Int {
            lock.lock(); defer { lock.unlock() }
            _count += 1
            return _count
        }
    }

    private final class ThreadSafeIssues: @unchecked Sendable {
        private let lock = NSLock()
        private var _issues: [RunIssue] = []
        func append(_ issue: RunIssue) {
            lock.lock(); defer { lock.unlock() }
            _issues.append(issue)
        }
        var issues: [RunIssue] {
            lock.lock(); defer { lock.unlock() }
            return _issues
        }
    }

    func testLoadReceiptThrowsForUnsupportedSchemaVersion() throws {
        let receiptURL = temporaryDirectoryURL.appendingPathComponent("audit_receipt_unsupported.json")
        // v3 is the current writer shape, so the first unsupported version is 4.
        let json = """
        {
            "schemaVersion": 4,
            "transfers": []
        }
        """
        try Data(json.utf8).write(to: receiptURL)

        XCTAssertThrowsError(try RevertExecutor().loadReceipt(at: receiptURL)) { error in
            guard case let RevertExecutorError.unsupportedSchema(version) = error else {
                XCTFail("Expected unsupportedSchema, got \(error)")
                return
            }
            XCTAssertEqual(version, 4)
        }
    }

    func testErrorDescriptionsCoverUnsupportedSchema() {
        let err = RevertExecutorError.unsupportedSchema(version: 4)
        XCTAssertNotNil(err.errorDescription)
        XCTAssertTrue(err.errorDescription?.contains("schema v4") == true)
    }

    func testQuarantineCorruptReceiptHandlesMoveFailure() throws {
        let nestedDir = temporaryDirectoryURL.appendingPathComponent("unwritable-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let receiptURL = nestedDir.appendingPathComponent("bad.json")
        try Data("bad".utf8).write(to: receiptURL)

        // Make parent directory read-only (no write/execute) to make renaming/moving files fail.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: nestedDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nestedDir.path)
        }

        let quarantined = RevertExecutor().quarantineCorruptReceipt(at: receiptURL)
        XCTAssertNil(quarantined, "Quarantine should return nil when moving/renaming the file fails")
    }

    func testSafePathContainmentHelpers() throws {
        let root = temporaryDirectoryURL.appendingPathComponent("container-root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let inside = root.appendingPathComponent("sub/file.txt")
        let outside = temporaryDirectoryURL.appendingPathComponent("outside.txt")

        XCTAssertTrue(SafePathContainment.isContained(inside, in: root))
        XCTAssertFalse(SafePathContainment.isContained(outside, in: root))

        // resolvedPath cases
        // 1. File exists
        try Data().write(to: outside)
        let path1 = SafePathContainment.resolvedPath(for: outside, treatAsDirectory: false)
        XCTAssertEqual(path1, outside.standardizedFileURL.resolvingSymlinksInPath().path)

        // 2. File does not exist but treatAsDirectory is true
        let nonExistent = root.appendingPathComponent("non-existent-dir")
        let path2 = SafePathContainment.resolvedPath(for: nonExistent, treatAsDirectory: true)
        XCTAssertEqual(path2, nonExistent.standardizedFileURL.resolvingSymlinksInPath().path)

        // 3. File does not exist and treatAsDirectory is false
        let nonExistentFile = root.appendingPathComponent("non-existent-file.txt")
        let path3 = SafePathContainment.resolvedPath(for: nonExistentFile, treatAsDirectory: false)
        XCTAssertEqual(path3, nonExistentFile.standardizedFileURL.path)
    }

    func testRevertUnlinkatFailure() throws {
        let nestedDir = temporaryDirectoryURL.appendingPathComponent("unlink-fail-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let fileURL = nestedDir.appendingPathComponent("file.txt")
        try Data("hello".utf8).write(to: fileURL)

        let hash = try FileIdentityHasher().hashIdentity(at: fileURL).rawValue
        let receipt = RevertReceipt(
            schemaVersion: 2,
            transfers: [
                RevertReceiptTransfer(source: "/source/file.txt", dest: fileURL.path, hash: hash)
            ]
        )

        // Make parent directory read-only so unlink fails
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: nestedDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nestedDir.path)
        }

        let observedIssues = ThreadSafeIssues()
        let observer = RevertExecutionObserver(
            onIssue: { issue in
                observedIssues.append(issue)
            }
        )

        let result = RevertExecutor().revert(
            receipt: receipt,
            observer: observer,
            destinationBoundary: nestedDir
        )

        XCTAssertEqual(result.revertedCount, 0)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(observedIssues.issues.contains(where: { $0.message.contains("Could not remove") }))
    }

    // MARK: - Presence (find-and-account C-07)

    // AGENTS-INVARIANT: 8
    // AGENTS-INVARIANT: 30
    func testInaccessibleDestinationIsCountedUnavailableAndNotDeleted() throws {
        let dstURL = temporaryDirectoryURL.appendingPathComponent("unreachable.jpg")
        let bytes = Data("alpha".utf8)
        try bytes.write(to: dstURL)
        let identity = try FileIdentityHasher().hashIdentity(at: dstURL)
        let receipt = RevertReceipt(
            transfers: [RevertReceiptTransfer(source: "/src/unreachable.jpg", dest: dstURL.path, hash: identity.rawValue)]
        )
        let issues = Recorder<RunIssue>()
        let progress = Recorder<Int>()

        let result = RevertExecutor(presenceChecker: FixedPresenceChecker(.inaccessible)).revert(
            receipt: receipt,
            observer: RevertExecutionObserver(
                onTaskProgress: { completed, _ in progress.append(completed) },
                onIssue: { issues.append($0) }
            ),
            destinationBoundary: temporaryDirectoryURL
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: dstURL.path), "A file that could not be checked must never be removed")
        XCTAssertEqual(try Data(contentsOf: dstURL), bytes)
        XCTAssertTrue(result.revertedPaths.isEmpty)
        XCTAssertEqual(result.unavailableCount, 1)
        XCTAssertEqual(result.missingCount, 0)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(result.totalTransfers, 1)
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues.values.first?.severity, .warning)
        XCTAssertEqual(
            issues.values.first?.message,
            "Couldn't be checked (the drive or folder can't be reached): \(dstURL.path)"
        )
        XCTAssertEqual(progress.count, 0, "Unavailable, like missing, does not advance reverted+skipped progress")
    }

    func testMissingStillCountsMissing() throws {
        let existingURL = temporaryDirectoryURL.appendingPathComponent("present.jpg")
        try Data("alpha".utf8).write(to: existingURL)
        let identity = try FileIdentityHasher().hashIdentity(at: existingURL)
        let goneURL = temporaryDirectoryURL.appendingPathComponent("never_existed.jpg")
        let issues = Recorder<RunIssue>()

        // Default checker: a path that does not exist.
        let real = RevertExecutor().revert(
            receipt: RevertReceipt(transfers: [RevertReceiptTransfer(source: "/src/gone.jpg", dest: goneURL.path, hash: "5_anyhash")]),
            observer: RevertExecutionObserver(onIssue: { issues.append($0) }),
            destinationBoundary: temporaryDirectoryURL
        )
        XCTAssertEqual(real.missingCount, 1)
        XCTAssertEqual(real.unavailableCount, 0)
        XCTAssertEqual(real.skippedCount, 0)
        XCTAssertTrue(real.revertedPaths.isEmpty)

        // The checker's answer is what counts: `.missing` is acted on exactly as before.
        let stubbed = RevertExecutor(presenceChecker: FixedPresenceChecker(.missing, exceptAt: temporaryDirectoryURL.path)).revert(
            receipt: RevertReceipt(transfers: [RevertReceiptTransfer(source: "/src/present.jpg", dest: existingURL.path, hash: identity.rawValue)]),
            observer: RevertExecutionObserver(onIssue: { issues.append($0) }),
            destinationBoundary: temporaryDirectoryURL
        )
        XCTAssertEqual(stubbed.missingCount, 1)
        XCTAssertEqual(stubbed.unavailableCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: existingURL.path))
        XCTAssertEqual(issues.count, 0, "Missing is silent, as it always was")
    }

    // AGENTS-INVARIANT: 30
    func testMissingUnderUnreachableDestinationIsUnavailableNotMissing() throws {
        // A drive that is not mounted makes every path under it read as ENOENT.
        let unreachableRoot = temporaryDirectoryURL.appendingPathComponent("NotMounted", isDirectory: true)
        let entryURL = unreachableRoot.appendingPathComponent("2024/05/a.jpg")
        let issues = Recorder<RunIssue>()

        let result = RevertExecutor().revert(
            receipt: RevertReceipt(transfers: [RevertReceiptTransfer(source: "/src/a.jpg", dest: entryURL.path, hash: "5_anyhash")]),
            observer: RevertExecutionObserver(onIssue: { issues.append($0) }),
            destinationBoundary: unreachableRoot
        )

        XCTAssertEqual(result.unavailableCount, 1)
        XCTAssertEqual(result.missingCount, 0)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertTrue(result.revertedPaths.isEmpty)
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(
            issues.values.first?.message,
            "Couldn't be checked (the drive or folder can't be reached): \(entryURL.path)"
        )
    }

    func testMissingUnderReachableDestinationStillCountsMissing() throws {
        let root = temporaryDirectoryURL.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let entryURL = root.appendingPathComponent("2024/05/gone.jpg")
        let issues = Recorder<RunIssue>()

        let result = RevertExecutor().revert(
            receipt: RevertReceipt(transfers: [RevertReceiptTransfer(source: "/src/gone.jpg", dest: entryURL.path, hash: "5_anyhash")]),
            observer: RevertExecutionObserver(onIssue: { issues.append($0) }),
            destinationBoundary: root
        )

        XCTAssertEqual(result.missingCount, 1)
        XCTAssertEqual(result.unavailableCount, 0)
        XCTAssertEqual(issues.count, 0)
    }

    func testMissingUnderReachableBoundaryCountsMissing() throws {
        let entryURL = temporaryDirectoryURL.appendingPathComponent("NotMounted/2024/gone.jpg")

        let result = RevertExecutor().revert(
            receipt: RevertReceipt(transfers: [RevertReceiptTransfer(source: "/src/gone.jpg", dest: entryURL.path, hash: "5_anyhash")]),
            destinationBoundary: temporaryDirectoryURL
        )

        XCTAssertEqual(result.missingCount, 1)
        XCTAssertEqual(result.unavailableCount, 0)
    }

    func testExistingPathStillRequiresHashMatch() throws {
        let changedURL = temporaryDirectoryURL.appendingPathComponent("changed.jpg")
        try Data("edited by the user".utf8).write(to: changedURL)
        let intactURL = temporaryDirectoryURL.appendingPathComponent("intact.jpg")
        try Data("alpha".utf8).write(to: intactURL)
        let intactIdentity = try FileIdentityHasher().hashIdentity(at: intactURL)
        let receipt = RevertReceipt(
            transfers: [
                RevertReceiptTransfer(source: "/src/changed.jpg", dest: changedURL.path, hash: "5_originalhash"),
                RevertReceiptTransfer(source: "/src/intact.jpg", dest: intactURL.path, hash: intactIdentity.rawValue),
            ]
        )

        let result = RevertExecutor(presenceChecker: FixedPresenceChecker(.exists)).revert(
            receipt: receipt,
            destinationBoundary: temporaryDirectoryURL
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: changedURL.path), "A hash mismatch is still preserved")
        XCTAssertFalse(FileManager.default.fileExists(atPath: intactURL.path))
        XCTAssertEqual(result.revertedPaths, [intactURL.path])
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(result.missingCount, 0)
        XCTAssertEqual(result.unavailableCount, 0)
    }

    func testDanglingLinkIsPreservedNotCountedMissing() throws {
        let linkURL = temporaryDirectoryURL.appendingPathComponent("dangling.jpg")
        try FileManager.default.createSymbolicLink(
            atPath: linkURL.path,
            withDestinationPath: temporaryDirectoryURL.appendingPathComponent("no_such_target").path
        )
        let issues = Recorder<RunIssue>()

        let result = RevertExecutor().revert(
            receipt: RevertReceipt(transfers: [RevertReceiptTransfer(source: "/src/dangling.jpg", dest: linkURL.path, hash: "5_anyhash")]),
            observer: RevertExecutionObserver(onIssue: { issues.append($0) }),
            destinationBoundary: temporaryDirectoryURL
        )

        XCTAssertEqual(result.missingCount, 0)
        XCTAssertEqual(result.unavailableCount, 0)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(result.revertedPaths.isEmpty)
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path), "The link itself must remain")
        XCTAssertTrue(
            issues.values.first?.message.contains("symlink") == true,
            "Got: \(issues.values.first?.message ?? "<no issue>")"
        )
    }

    /// The engine counts an unreachable path as handled, so a cancel that lands
    /// after the last receipt entry is not reported as "stopped early".
    @MainActor
    func testAllUnavailableRevertIsNotStoppedEarly() async throws {
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        let photoURL = destinationURL.appendingPathComponent("unreachable.jpg")
        try Data("alpha".utf8).write(to: photoURL)
        let identity = try FileIdentityHasher().hashIdentity(at: photoURL)

        let receiptURL = destinationURL.appendingPathComponent("audit_receipt_test.json")
        let receiptJSON = """
        {
            "transfers": [
                { "source": "/src/unreachable.jpg", "dest": "\(photoURL.path)", "hash": "\(identity.rawValue)" }
            ]
        }
        """
        try Data(receiptJSON.utf8).write(to: receiptURL)

        let checker = CancellingPresenceChecker(.inaccessible)
        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: UnusedProfilesRepository(profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")),
            revertExecutor: RevertExecutor(presenceChecker: checker)
        )
        // Cancel while the only entry is being checked: afterwards nothing is
        // left to process, so the run was not cut short.
        checker.onCheck = {
            DispatchQueue.main.sync {
                MainActor.assumeIsolated { engine.cancelCurrentRun() }
            }
        }

        var summary: RunSummary?
        for try await event in try engine.revert(receiptURL: receiptURL, destinationRoot: destinationURL.path) {
            if case let .complete(s) = event { summary = s }
        }

        XCTAssertEqual(summary?.status, .reverted)
        XCTAssertEqual(summary?.metrics.unavailableCount, 1)
        XCTAssertEqual(summary?.metrics.revertedCount, 0)
        XCTAssertEqual(summary?.metrics.missingCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: photoURL.path))
    }
}

private struct FixedPresenceChecker: FilesystemPresenceChecking {
    let answer: FilesystemPresence
    /// A path that always reads as present, so the destination-root probe can
    /// succeed while the receipt entries are answered by `answer`.
    let exceptAt: String?
    init(_ answer: FilesystemPresence, exceptAt: String? = nil) {
        self.answer = answer
        self.exceptAt = exceptAt
    }
    func presence(at path: String) -> FilesystemPresence {
        path == exceptAt ? .exists : answer
    }
}

private final class CancellingPresenceChecker: FilesystemPresenceChecking, @unchecked Sendable {
    let answer: FilesystemPresence
    var onCheck: (@Sendable () -> Void)?
    init(_ answer: FilesystemPresence) { self.answer = answer }
    func presence(at path: String) -> FilesystemPresence {
        // Only the receipt entry triggers the cancel, not the destination-root probe before the loop.
        if path.hasSuffix(".jpg") { onCheck?() }
        return answer
    }
}

/// Revert never reads profiles; this satisfies the engine's initialiser only.
private final class UnusedProfilesRepository: ProfilesRepositorying {
    private let storedProfilesFileURL: URL
    init(profilesFileURL: URL) { storedProfilesFileURL = profilesFileURL }
    func profilesFileURL() -> URL { storedProfilesFileURL }
    func loadProfiles() throws -> [Profile] { [] }
    func save(profile: Profile) throws {}
    func deleteProfile(named name: String) throws {}
}
