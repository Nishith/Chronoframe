import Darwin
import Foundation
import XCTest
@testable import ChronoframeCore

/// Receipts are written into `.organize_logs` inside the user-selected
/// destination, where a receipt's name is visible for the whole run (the
/// pending receipt uses it). Whatever sits at the old predictable
/// `<receipt>.tmp` name must never receive the write.
final class ReceiptDurabilityTests: XCTestCase {
    private func makeDirectory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ReceiptDurability-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeSentinel(in directory: URL) throws -> URL {
        let sentinel = directory.appendingPathComponent("sentinel-\(UUID().uuidString).txt")
        try Data("SENTINEL".utf8).write(to: sentinel)
        return sentinel
    }

    private let receiptData = Data(#"{"status":"COMPLETED"}"#.utf8)

    private func receiptURL(in logs: URL) -> URL {
        logs.appendingPathComponent("audit_receipt_20260927_120000_run.json")
    }

    // AGENTS-INVARIANT: 9
    // AGENTS-INVARIANT: 26
    func testLinkAtPredictableTempNameIsNeverWrittenThrough() throws {
        let logs = try makeDirectory()
        let sentinel = try makeSentinel(in: try makeDirectory())
        let predictableTemp = receiptURL(in: logs).appendingPathExtension("tmp")
        try FileManager.default.createSymbolicLink(at: predictableTemp, withDestinationURL: sentinel)

        try ReceiptDurability.durablyWrite(data: receiptData, to: receiptURL(in: logs))

        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "SENTINEL")
        XCTAssertEqual(try Data(contentsOf: receiptURL(in: logs)), receiptData)
    }

    // AGENTS-INVARIANT: 9
    // AGENTS-INVARIANT: 26
    func testHardLinkAtPredictableTempNameIsNeverWrittenThrough() throws {
        let logs = try makeDirectory()
        let sentinel = try makeSentinel(in: logs)
        try FileManager.default.linkItem(at: sentinel, to: receiptURL(in: logs).appendingPathExtension("tmp"))

        try ReceiptDurability.durablyWrite(data: receiptData, to: receiptURL(in: logs))

        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "SENTINEL")
        XCTAssertEqual(try Data(contentsOf: receiptURL(in: logs)), receiptData)
    }

    func testFifoAtPredictableTempNameDoesNotBlockTheWrite() throws {
        let logs = try makeDirectory()
        XCTAssertEqual(mkfifo(receiptURL(in: logs).appendingPathExtension("tmp").path, S_IRUSR | S_IWUSR), 0)

        try ReceiptDurability.durablyWrite(data: receiptData, to: receiptURL(in: logs))

        XCTAssertEqual(try Data(contentsOf: receiptURL(in: logs)), receiptData)
    }

    // AGENTS-INVARIANT: 26
    func testLinkAtReceiptNameIsReplacedNotWrittenThrough() throws {
        let logs = try makeDirectory()
        let sentinel = try makeSentinel(in: try makeDirectory())
        try FileManager.default.createSymbolicLink(at: receiptURL(in: logs), withDestinationURL: sentinel)

        try ReceiptDurability.durablyWrite(data: receiptData, to: receiptURL(in: logs))

        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "SENTINEL")
        let attributes = try FileManager.default.attributesOfItem(atPath: receiptURL(in: logs).path)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeRegular)
        XCTAssertEqual(try Data(contentsOf: receiptURL(in: logs)), receiptData)
    }

    func testRewritingAReceiptReplacesItAndLeavesNoTemporaryFiles() throws {
        let logs = try makeDirectory()
        try ReceiptDurability.durablyWrite(data: Data(#"{"status":"PENDING"}"#.utf8), to: receiptURL(in: logs))

        try ReceiptDurability.durablyWrite(data: receiptData, to: receiptURL(in: logs))

        XCTAssertEqual(try Data(contentsOf: receiptURL(in: logs)), receiptData)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: logs.path),
            [receiptURL(in: logs).lastPathComponent]
        )
    }

    func testFailedRenameThrowsAndRemovesOnlyItsOwnTemp() throws {
        let logs = try makeDirectory()
        // A directory at the receipt name makes the final rename fail.
        let receipt = receiptURL(in: logs)
        try FileManager.default.createDirectory(at: receipt, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: receipt.appendingPathComponent("inside.txt"))
        let bystander = logs.appendingPathComponent("audit_receipt_other.json.tmp")
        try Data("BYSTANDER".utf8).write(to: bystander)

        XCTAssertThrowsError(try ReceiptDurability.durablyWrite(data: receiptData, to: receipt))

        XCTAssertEqual(
            Set(try FileManager.default.contentsOfDirectory(atPath: logs.path)),
            [receipt.lastPathComponent, bystander.lastPathComponent]
        )
        XCTAssertEqual(try String(contentsOf: bystander, encoding: .utf8), "BYSTANDER")
        XCTAssertEqual(try Data(contentsOf: receipt.appendingPathComponent("inside.txt")), Data("keep".utf8))
    }

    func testUnwritableDirectoryThrowsWithoutLeavingFiles() throws {
        let logs = try makeDirectory()
        XCTAssertEqual(chmod(logs.path, S_IRUSR | S_IXUSR), 0)
        addTeardownBlock { _ = chmod(logs.path, S_IRWXU) }
        try XCTSkipIf(access(logs.path, W_OK) == 0, "Directory stayed writable (running with elevated privileges).")

        XCTAssertThrowsError(try ReceiptDurability.durablyWrite(data: receiptData, to: receiptURL(in: logs)))

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: logs.path), [])
    }

    // AGENTS-INVARIANT: 2
    // AGENTS-INVARIANT: 28
    func testDurablyWriteFallsBackToPlainFsyncOnRemoteENOTSUP() throws {
        let logs = try makeDirectory()
        let savedFull = ReceiptDurability.fullFsyncProvider
        let savedPlain = ReceiptDurability.plainFsyncProvider
        let savedPolicy = ReceiptDurability.remotePolicyProvider
        addTeardownBlock {
            ReceiptDurability.fullFsyncProvider = savedFull
            ReceiptDurability.plainFsyncProvider = savedPlain
            ReceiptDurability.remotePolicyProvider = savedPolicy
        }

        let plainCalled = ManagedAtomicCounter()
        ReceiptDurability.fullFsyncProvider = { _ in
            errno = ENOTSUP
            return -1
        }
        ReceiptDurability.plainFsyncProvider = { fd in
            plainCalled.increment()
            return fsync(fd)
        }
        ReceiptDurability.remotePolicyProvider = { url in
            NASRemoteCopyPolicy(
                isRemote: true,
                volume: NASVolumeObservation(
                    kind: .remote,
                    fileSystemType: "smbfs",
                    mountPoint: url.path,
                    serverHost: "nas.local",
                    shareName: "photos",
                    fileSystemID: 42,
                    observedPath: url.path
                )
            )
        }

        try ReceiptDurability.durablyWrite(data: receiptData, to: receiptURL(in: logs))
        XCTAssertEqual(plainCalled.value, 1, "Remote ENOTSUP must fall back to fsync")
        XCTAssertEqual(try Data(contentsOf: receiptURL(in: logs)), receiptData)

        // Local volume must NOT fall back on ENOTSUP (INV-02).
        ReceiptDurability.remotePolicyProvider = { _ in .local }
        XCTAssertThrowsError(try ReceiptDurability.durablyWrite(data: receiptData, to: receiptURL(in: logs))) { error in
            XCTAssertEqual((error as NSError).code, Int(ENOTSUP))
        }
    }

    // AGENTS-INVARIANT: 2
    // AGENTS-INVARIANT: 28
    func testDurablyWriteClosesFileDescriptorBeforeRename() throws {
        let logs = try makeDirectory()
        let savedFull = ReceiptDurability.fullFsyncProvider
        let savedRename = ReceiptDurability.renameProvider
        addTeardownBlock {
            ReceiptDurability.fullFsyncProvider = savedFull
            ReceiptDurability.renameProvider = savedRename
        }

        let capturedFD = ManagedAtomicBox<Int32>(-1)
        let fdWasOpenAtRename = ManagedAtomicBox<Bool>(false)
        ReceiptDurability.fullFsyncProvider = { fd in
            capturedFD.set(fd)
            return fcntl(fd, F_FULLFSYNC)
        }
        ReceiptDurability.renameProvider = { src, dst in
            let fd = capturedFD.get()
            if fd >= 0 && fcntl(fd, F_GETFD) != -1 {
                fdWasOpenAtRename.set(true)
            }
            return Darwin.rename(src, dst)
        }

        try ReceiptDurability.durablyWrite(data: receiptData, to: receiptURL(in: logs))
        XCTAssertGreaterThanOrEqual(capturedFD.get(), 0)
        XCTAssertFalse(fdWasOpenAtRename.get(), "Temp file descriptor must be closed before Darwin.rename (SMB safety)")
    }

    // AGENTS-INVARIANT: 2
    // AGENTS-INVARIANT: 28
    func testReplaceFileAndStreamingReceiptFinishPropagateFlushErrors() throws {
        let destination = try makeDirectory()
        let logs = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)

        let writer = try StreamingAuditReceiptWriter(
            destinationRoot: destination,
            runID: UUID(),
            createdAt: Date()
        )
        try writer.appendTransfer(sourcePath: "/src/a.jpg", destinationPath: "/dst/a.jpg", hash: "1_abc")

        let savedFull = ReceiptDurability.fullFsyncProvider
        let savedPolicy = ReceiptDurability.remotePolicyProvider
        addTeardownBlock {
            ReceiptDurability.fullFsyncProvider = savedFull
            ReceiptDurability.remotePolicyProvider = savedPolicy
        }
        ReceiptDurability.remotePolicyProvider = { _ in .local }
        ReceiptDurability.fullFsyncProvider = { _ in
            errno = EIO
            return -1
        }

        let target = logs.appendingPathComponent("report.csv")
        XCTAssertThrowsError(
            try DestinationMetadataFile.replaceFile(at: target) { try $0.write(contentsOf: Data("ok".utf8)) }
        ) { error in
            XCTAssertEqual((error as NSError).code, Int(EIO))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))

        XCTAssertThrowsError(
            try writer.finish(
                status: "COMPLETED",
                abortReason: nil,
                attemptedJobs: 1,
                failedCount: 0,
                verifyCopies: true
            )
        ) { error in
            XCTAssertEqual((error as NSError).code, Int(EIO))
        }
    }

    // AGENTS-INVARIANT: 2
    // AGENTS-INVARIANT: 28
    func testRemoteFlushFallbackPositiveAndNegativeErrorMatrix() throws {
        let destination = try makeDirectory()
        let logs = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)

        let savedFull = ReceiptDurability.fullFsyncProvider
        let savedPlain = ReceiptDurability.plainFsyncProvider
        let savedPolicy = ReceiptDurability.remotePolicyProvider
        addTeardownBlock {
            ReceiptDurability.fullFsyncProvider = savedFull
            ReceiptDurability.plainFsyncProvider = savedPlain
            ReceiptDurability.remotePolicyProvider = savedPolicy
        }

        ReceiptDurability.remotePolicyProvider = { url in
            NASRemoteCopyPolicy(
                isRemote: true,
                volume: NASVolumeObservation(
                    kind: .remote,
                    fileSystemType: "smbfs",
                    mountPoint: url.path,
                    serverHost: "nas.local",
                    shareName: "photos",
                    fileSystemID: 7,
                    observedPath: url.path
                )
            )
        }

        // Positive: EINVAL and ENOTTY fall back to fsync across durablyWrite, fsyncFile, replaceFile, and StreamingAuditReceiptWriter.finish.
        for fallbackErrno in [EINVAL, ENOTTY] {
            let plainCalls = ManagedAtomicCounter()
            ReceiptDurability.fullFsyncProvider = { _ in
                errno = fallbackErrno
                return -1
            }
            ReceiptDurability.plainFsyncProvider = { fd in
                plainCalls.increment()
                return fsync(fd)
            }

            let receipt = logs.appendingPathComponent("receipt-\(fallbackErrno).json")
            try ReceiptDurability.durablyWrite(data: receiptData, to: receipt)
            try ReceiptDurability.fsyncFile(atPath: receipt.path)
            let csv = logs.appendingPathComponent("report-\(fallbackErrno).csv")
            try DestinationMetadataFile.replaceFile(at: csv) { try $0.write(contentsOf: Data("row\n".utf8)) }
            let writer = try StreamingAuditReceiptWriter(
                destinationRoot: destination,
                runID: UUID(),
                createdAt: Date()
            )
            try writer.appendTransfer(sourcePath: "/src/a.jpg", destinationPath: "/dst/a.jpg", hash: "1_abc")
            try writer.finish(status: "COMPLETED", abortReason: nil, attemptedJobs: 1, failedCount: 0, verifyCopies: true)
            XCTAssertGreaterThanOrEqual(plainCalls.value, 5)
        }

        // Negative 1: Remote ENOTSUP where fallback fsync ALSO fails must throw and leave no temp file.
        ReceiptDurability.fullFsyncProvider = { _ in
            errno = ENOTSUP
            return -1
        }
        ReceiptDurability.plainFsyncProvider = { _ in
            errno = EIO
            return -1
        }
        let failedFallbackURL = logs.appendingPathComponent("failed-fallback.json")
        XCTAssertThrowsError(try ReceiptDurability.durablyWrite(data: receiptData, to: failedFallbackURL)) { error in
            XCTAssertEqual((error as NSError).code, Int(EIO))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: failedFallbackURL.path))

        // Negative 2: Remote non-fallback errno (EIO) must NOT invoke plain fsync and must throw.
        let unexpectedPlainCalls = ManagedAtomicCounter()
        ReceiptDurability.fullFsyncProvider = { _ in
            errno = EIO
            return -1
        }
        ReceiptDurability.plainFsyncProvider = { fd in
            unexpectedPlainCalls.increment()
            return fsync(fd)
        }
        let remoteIOURL = logs.appendingPathComponent("remote-eio.json")
        XCTAssertThrowsError(try ReceiptDurability.durablyWrite(data: receiptData, to: remoteIOURL)) { error in
            XCTAssertEqual((error as NSError).code, Int(EIO))
        }
        XCTAssertEqual(unexpectedPlainCalls.value, 0, "EIO on remote must fail directly without falling back to fsync")
    }
}

private final class ManagedAtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private final class ManagedAtomicBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ value: T) { self.storage = value }
    func set(_ value: T) {
        lock.lock()
        storage = value
        lock.unlock()
    }
    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
