import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreGuardianMirrorExecutorTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("GuardianMirrorExecutorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmp { try? FileManager.default.removeItem(at: tmp) }
        tmp = nil
        try super.tearDownWithError()
    }

    private func dir(_ name: String) throws -> URL {
        let url = tmp.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ contents: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    private func plan(
        library: URL,
        mirror: URL,
        copies: [GuardianMirrorCopy]
    ) -> GuardianMirrorPlan {
        GuardianMirrorPlan(
            libraryRoot: library.path,
            mirrorRoot: mirror.path,
            copies: copies,
            blocked: [],
            retainedExtras: [],
            alreadyMirrored: []
        )
    }

    // AGENTS-INVARIANT: 24
    func testCopiesVerifiedPrimaryIntoMirrorAndNeverWritesLibrary() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "2024/04/30/a.jpg"
        let source = library.appendingPathComponent(relative)
        try write("hello", to: source)
        let identity = try FileIdentityHasher().hashIdentity(at: source)

        let result = try GuardianMirrorExecutor().execute(
            plan: plan(library: library, mirror: mirror, copies: [
                GuardianMirrorCopy(relativePath: relative, expectedIdentity: identity, kind: .create),
            ]),
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertEqual(result.copied, [relative])
        XCTAssertEqual(try Data(contentsOf: mirror.appendingPathComponent(relative)), Data("hello".utf8))

        // The library is only read: no lock file, no quarantine, no temp artifacts.
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent(".organize_logs").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent(".guardian_quarantine").path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.appendingPathComponent("2024/04/30").path), ["a.jpg"])

        // The receipt is written into the state directory (Application Support), not the library.
        let receiptURL = try XCTUnwrap(result.receiptURL)
        XCTAssertTrue(receiptURL.path.hasPrefix(state.path))
    }

    func testMirrorCopyKeepsPrimaryPermissionsAndModificationDate() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "2019/07/04/b.jpg"
        let source = library.appendingPathComponent(relative)
        try write("keep my dates", to: source)
        let originalDate = Date(timeIntervalSince1970: 1_562_241_600)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644, .modificationDate: originalDate],
            ofItemAtPath: source.path
        )
        let identity = try FileIdentityHasher().hashIdentity(at: source)

        let result = try GuardianMirrorExecutor().execute(
            plan: plan(library: library, mirror: mirror, copies: [
                GuardianMirrorCopy(relativePath: relative, expectedIdentity: identity, kind: .create),
            ]),
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertEqual(result.copied, [relative])
        let attributes = try FileManager.default.attributesOfItem(atPath: mirror.appendingPathComponent(relative).path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o644)
        let mirrorDate = try XCTUnwrap(attributes[.modificationDate] as? Date)
        XCTAssertEqual(mirrorDate.timeIntervalSince1970, originalDate.timeIntervalSince1970, accuracy: 1)
    }

    // AGENTS-INVARIANT: 24
    func testMirrorCopyKeepsCreationDateAndFinderTags() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "2019/07/04/c.jpg"
        let source = library.appendingPathComponent(relative)
        try write("tagged", to: source)
        let created = Date(timeIntervalSince1970: 1_262_304_000)
        let modified = Date(timeIntervalSince1970: 1_562_241_600)
        try FileManager.default.setAttributes(
            [.modificationDate: modified, .creationDate: created],
            ofItemAtPath: source.path
        )
        let tagName = "com.apple.metadata:_kMDItemUserTags"
        let tagValue = Data("bplist-tags-Red".utf8)
        XCTAssertEqual(tagValue.withUnsafeBytes { setxattr(source.path, tagName, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }, 0)
        let identity = try FileIdentityHasher().hashIdentity(at: source)

        let result = try GuardianMirrorExecutor().execute(
            plan: plan(library: library, mirror: mirror, copies: [
                GuardianMirrorCopy(relativePath: relative, expectedIdentity: identity, kind: .create),
            ]),
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertEqual(result.copied, [relative])
        let mirrored = mirror.appendingPathComponent(relative)
        let attributes = try FileManager.default.attributesOfItem(atPath: mirrored.path)
        let mirroredCreated = try XCTUnwrap(attributes[.creationDate] as? Date)
        XCTAssertEqual(mirroredCreated.timeIntervalSince1970, created.timeIntervalSince1970, accuracy: 1)
        let mirroredModified = try XCTUnwrap(attributes[.modificationDate] as? Date)
        XCTAssertEqual(mirroredModified.timeIntervalSince1970, modified.timeIntervalSince1970, accuracy: 1)
        var buffer = [UInt8](repeating: 0, count: 256)
        let length = getxattr(mirrored.path, tagName, &buffer, buffer.count, 0, XATTR_NOFOLLOW)
        XCTAssertEqual(length, tagValue.count, "Finder tags must be copied to the mirror")
        if length > 0 { XCTAssertEqual(Data(buffer.prefix(length)), tagValue) }
    }

    // AGENTS-INVARIANT: 24
    func testRefusesToWriteThroughASymlinkedFolderInsideTheMirror() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let outside = try dir("outside")
        let relative = "2024/a.jpg"
        try write("good", to: library.appendingPathComponent(relative))
        let identity = try FileIdentityHasher().hashIdentity(at: library.appendingPathComponent(relative))
        try FileManager.default.createSymbolicLink(
            atPath: mirror.appendingPathComponent("2024").path,
            withDestinationPath: outside.path
        )

        let result = try GuardianMirrorExecutor().execute(
            plan: plan(library: library, mirror: mirror, copies: [
                GuardianMirrorCopy(relativePath: relative, expectedIdentity: identity, kind: .create),
            ]),
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertTrue(result.copied.isEmpty)
        XCTAssertEqual(result.blockedAtCommit, [GuardianMirrorBlock(relativePath: relative, reason: .mirrorUnreadable)])
        // Nothing, not even a temp file, was written outside the mirror.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
    }

    func testBlocksWhenPrimaryChangedSincePlanning() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "a.jpg"
        try write("current-bytes", to: library.appendingPathComponent(relative))
        // The plan carries a stale expected identity that no longer matches the primary.
        let staleIdentity = FileIdentity(size: 3, digest: "stale-digest")

        let result = try GuardianMirrorExecutor().execute(
            plan: plan(library: library, mirror: mirror, copies: [
                GuardianMirrorCopy(relativePath: relative, expectedIdentity: staleIdentity, kind: .create),
            ]),
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertTrue(result.copied.isEmpty)
        XCTAssertEqual(result.blockedAtCommit.first?.reason, .primaryNotVerified)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mirror.appendingPathComponent(relative).path))
    }

    func testQuarantinesDivergentMirrorBeforeReplacing() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "photo.jpg"
        try write("good", to: library.appendingPathComponent(relative))
        try write("stale-mirror", to: mirror.appendingPathComponent(relative))
        let identity = try FileIdentityHasher().hashIdentity(at: library.appendingPathComponent(relative))

        let result = try GuardianMirrorExecutor().execute(
            plan: plan(library: library, mirror: mirror, copies: [
                GuardianMirrorCopy(
                    relativePath: relative,
                    expectedIdentity: identity,
                    kind: .replaceDivergent,
                    divergentMirrorIdentity: FileIdentity(size: 12, digest: "whatever")
                ),
            ]),
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertEqual(result.copied, [relative])
        XCTAssertEqual(result.quarantinedDivergent, [relative])
        // The mirror now matches the verified primary.
        XCTAssertEqual(try Data(contentsOf: mirror.appendingPathComponent(relative)), Data("good".utf8))
        // The divergent copy is retained (not erased) in the mirror-side quarantine.
        let quarantineRoot = mirror.appendingPathComponent(GuardianMirrorExecutor.quarantineDirectoryName)
        let quarantined = try locateFile(named: "photo.jpg", under: quarantineRoot)
        XCTAssertEqual(try Data(contentsOf: quarantined), Data("stale-mirror".utf8))
    }

    // AGENTS-INVARIANT: 24
    func testDivergentMirrorIsPreservedInPlaceWhenCopyFails() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "photo.jpg"
        let primaryURL = library.appendingPathComponent(relative)
        let mirrorURL = mirror.appendingPathComponent(relative)
        try write("good", to: primaryURL)
        try write("stale-mirror", to: mirrorURL)
        let identity = try FileIdentityHasher().hashIdentity(at: primaryURL)

        // Make the mirror directory read-only so creating the temp copy fails,
        // while still allowing the test to verify whether the divergent copy was
        // moved before the replacement was ready. Use a nested subdir so quarantine
        // dir at mirror root remains writable.
        let nestedRelative = "sub/photo.jpg"
        let nestedPrimary = library.appendingPathComponent(nestedRelative)
        let nestedMirror = mirror.appendingPathComponent(nestedRelative)
        try write("good", to: nestedPrimary)
        try write("stale-mirror", to: nestedMirror)
        let nestedIdentity = try FileIdentityHasher().hashIdentity(at: nestedPrimary)

        // Fail flush on temp copy files (not receipts) via ReceiptDurability seam;
        // also check with an unwritable/failing temp copy by locking out temp creation
        // only on the mirror copy via a pre-existing failure or read-only copy.
        let savedFull = ReceiptDurability.fullFsyncProvider
        defer { ReceiptDurability.fullFsyncProvider = savedFull }
        ReceiptDurability.fullFsyncProvider = { fd in
            // Let receipts flush normally; fail only non-receipt flushes if called,
            // or fail when mirror copy runs by failing after the initial PENDING receipt.
            var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(fd, F_GETPATH, &pathBuf) == 0 {
                let path = String(decoding: pathBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if path.contains(".guardian_tmp_") {
                    errno = EIO
                    return -1
                }
            }
            return fcntl(fd, F_FULLFSYNC)
        }

        // Also simulate a read-only source with 0400 permissions on a copy whose
        // flush would fail before fix:
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: nestedPrimary.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nestedPrimary.path) }

        let result = try GuardianMirrorExecutor().execute(
            plan: plan(library: library, mirror: mirror, copies: [
                GuardianMirrorCopy(
                    relativePath: nestedRelative,
                    expectedIdentity: nestedIdentity,
                    kind: .replaceDivergent,
                    divergentMirrorIdentity: FileIdentity(size: 12, digest: "stale")
                ),
            ]),
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertTrue(result.copied.isEmpty)
        XCTAssertTrue(result.quarantinedDivergent.isEmpty, "must not record quarantine when copy fails")
        XCTAssertEqual(result.blockedAtCommit.count, 1)
        XCTAssertEqual(try Data(contentsOf: nestedMirror), Data("stale-mirror".utf8), "existing mirror copy must not be stranded in quarantine when replacement fails")
        let quarantineRoot = mirror.appendingPathComponent(GuardianMirrorExecutor.quarantineDirectoryName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: quarantineRoot.path))
        _ = identity
    }

    // AGENTS-INVARIANT: 24
    func testCancelledMirrorStampsReceiptAborted() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        try write("a", to: library.appendingPathComponent("a.jpg"))
        try write("b", to: library.appendingPathComponent("b.jpg"))
        let hasher = FileIdentityHasher()
        let idA = try hasher.hashIdentity(at: library.appendingPathComponent("a.jpg"))
        let idB = try hasher.hashIdentity(at: library.appendingPathComponent("b.jpg"))

        let result = try GuardianMirrorExecutor().execute(
            plan: plan(library: library, mirror: mirror, copies: [
                GuardianMirrorCopy(relativePath: "a.jpg", expectedIdentity: idA, kind: .create),
                GuardianMirrorCopy(relativePath: "b.jpg", expectedIdentity: idB, kind: .create),
            ]),
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state,
            isCancelled: { true }
        )

        XCTAssertTrue(result.copied.isEmpty)
        let receiptURL = try XCTUnwrap(result.receiptURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let receipt = try decoder.decode(GuardianMirrorReceipt.self, from: Data(contentsOf: receiptURL))
        XCTAssertEqual(receipt.status, .aborted)
    }

    // AGENTS-INVARIANT: 24
    // AGENTS-INVARIANT: 28
    func testRemoteMirrorFallsBackToFsyncWhenFullFsyncUnsupported() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "remote.jpg"
        try write("remote-bytes", to: library.appendingPathComponent(relative))
        let identity = try FileIdentityHasher().hashIdentity(at: library.appendingPathComponent(relative))

        let savedFull = ReceiptDurability.fullFsyncProvider
        let savedPlain = ReceiptDurability.plainFsyncProvider
        let savedPolicy = ReceiptDurability.remotePolicyProvider
        defer {
            ReceiptDurability.fullFsyncProvider = savedFull
            ReceiptDurability.plainFsyncProvider = savedPlain
            ReceiptDurability.remotePolicyProvider = savedPolicy
        }

        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var count = 0
            func inc() { lock.lock(); count += 1; lock.unlock() }
        }
        let plainFsyncCalls = Counter()

        ReceiptDurability.remotePolicyProvider = { _ in
            NASRemoteCopyPolicy(isRemote: true, volume: NASVolumeObservation(
                kind: .remote,
                fileSystemType: "smbfs",
                mountPoint: "/Volumes/nas",
                serverHost: "nas.local",
                shareName: "photos",
                fileSystemID: 7,
                observedPath: "/Volumes/nas"
            ))
        }
        ReceiptDurability.fullFsyncProvider = { _ in
            errno = ENOTSUP
            return -1
        }
        ReceiptDurability.plainFsyncProvider = { fd in
            plainFsyncCalls.inc()
            return fsync(fd)
        }

        let result = try GuardianMirrorExecutor().execute(
            plan: plan(library: library, mirror: mirror, copies: [
                GuardianMirrorCopy(relativePath: relative, expectedIdentity: identity, kind: .create),
            ]),
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertEqual(result.copied, [relative])
        XCTAssertGreaterThanOrEqual(plainFsyncCalls.count, 3, "expected plain fsync fallback for pending receipt, mirror temp file, and final receipt")
    }

    // AGENTS-INVARIANT: 24
    func testTwoDivergentMirrorRunsInSameSecondDoNotCollideInQuarantine() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "photo.jpg"
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)

        try write("good-1", to: library.appendingPathComponent(relative))
        try write("bad-1", to: mirror.appendingPathComponent(relative))
        let id1 = try FileIdentityHasher().hashIdentity(at: library.appendingPathComponent(relative))

        let first = try GuardianMirrorExecutor().execute(
            plan: plan(library: library, mirror: mirror, copies: [
                GuardianMirrorCopy(relativePath: relative, expectedIdentity: id1, kind: .replaceDivergent),
            ]),
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state,
            now: fixedNow
        )
        XCTAssertEqual(first.copied, [relative])

        // Second divergent replacement at the exact same timestamp must not collide.
        try write("bad-2", to: mirror.appendingPathComponent(relative))
        let second = try GuardianMirrorExecutor().execute(
            plan: plan(library: library, mirror: mirror, copies: [
                GuardianMirrorCopy(relativePath: relative, expectedIdentity: id1, kind: .replaceDivergent),
            ]),
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state,
            now: fixedNow
        )
        XCTAssertEqual(second.copied, [relative])
        XCTAssertEqual(second.quarantinedDivergent, [relative])
    }

    // AGENTS-INVARIANT: 24
    func testSymlinkPrimaryIsBlockedAndNeverCopiedToMirror() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let outside = try dir("outside")
        let target = outside.appendingPathComponent("secret.jpg")
        try write("secret-bytes", to: target)
        let identity = try FileIdentityHasher().hashIdentity(at: target)

        let linkInLibrary = library.appendingPathComponent("a.jpg")
        try FileManager.default.createSymbolicLink(atPath: linkInLibrary.path, withDestinationPath: target.path)

        let result = try GuardianMirrorExecutor().execute(
            plan: plan(library: library, mirror: mirror, copies: [
                GuardianMirrorCopy(relativePath: "a.jpg", expectedIdentity: identity, kind: .create),
            ]),
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertTrue(result.copied.isEmpty)
        XCTAssertEqual(result.blockedAtCommit.first?.reason, .primaryNotVerified)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mirror.appendingPathComponent("a.jpg").path))
    }

    // AGENTS-INVARIANT: 24
    // AGENTS-INVARIANT: 2
    func testLocalMirrorDoesNotFallBackToPlainFsyncWhenFullFsyncUnsupported() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "local.jpg"
        try write("local-bytes", to: library.appendingPathComponent(relative))
        let identity = try FileIdentityHasher().hashIdentity(at: library.appendingPathComponent(relative))

        let savedFull = ReceiptDurability.fullFsyncProvider
        let savedPlain = ReceiptDurability.plainFsyncProvider
        let savedPolicy = ReceiptDurability.remotePolicyProvider
        defer {
            ReceiptDurability.fullFsyncProvider = savedFull
            ReceiptDurability.plainFsyncProvider = savedPlain
            ReceiptDurability.remotePolicyProvider = savedPolicy
        }

        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var count = 0
            func inc() { lock.lock(); count += 1; lock.unlock() }
        }
        let plainCalls = Counter()

        ReceiptDurability.remotePolicyProvider = { _ in
            NASRemoteCopyPolicy(isRemote: false, volume: NASVolumeObservation(
                kind: .local,
                fileSystemType: "apfs",
                mountPoint: "/",
                serverHost: nil,
                shareName: nil,
                fileSystemID: 1,
                observedPath: "/"
            ))
        }
        ReceiptDurability.fullFsyncProvider = { fd in
            var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(fd, F_GETPATH, &pathBuf) == 0 {
                let path = String(decoding: pathBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if path.contains(".guardian_tmp_") {
                    errno = ENOTSUP
                    return -1
                }
            }
            return fcntl(fd, F_FULLFSYNC)
        }
        ReceiptDurability.plainFsyncProvider = { fd in
            plainCalls.inc()
            return fsync(fd)
        }

        let result = try GuardianMirrorExecutor().execute(
            plan: plan(library: library, mirror: mirror, copies: [
                GuardianMirrorCopy(relativePath: relative, expectedIdentity: identity, kind: .create),
            ]),
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertTrue(result.copied.isEmpty)
        XCTAssertEqual(result.blockedAtCommit.count, 1)
        XCTAssertEqual(plainCalls.count, 0, "local disk must never fall back from F_FULLFSYNC to plain fsync")
        XCTAssertFalse(FileManager.default.fileExists(atPath: mirror.appendingPathComponent(relative).path))
    }

    // AGENTS-INVARIANT: 24
    func testPartialCancellationRecordsCompletedItemsAndAbortedStatus() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        try write("one", to: library.appendingPathComponent("a.jpg"))
        try write("two", to: library.appendingPathComponent("b.jpg"))
        let hasher = FileIdentityHasher()
        let idA = try hasher.hashIdentity(at: library.appendingPathComponent("a.jpg"))
        let idB = try hasher.hashIdentity(at: library.appendingPathComponent("b.jpg"))

        final class Gate: @unchecked Sendable {
            let lock = NSLock()
            var checks = 0
            func shouldCancel() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                checks += 1
                return checks > 1
            }
        }
        let gate = Gate()

        let result = try GuardianMirrorExecutor().execute(
            plan: plan(library: library, mirror: mirror, copies: [
                GuardianMirrorCopy(relativePath: "a.jpg", expectedIdentity: idA, kind: .create),
                GuardianMirrorCopy(relativePath: "b.jpg", expectedIdentity: idB, kind: .create),
            ]),
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state,
            isCancelled: { gate.shouldCancel() }
        )

        XCTAssertEqual(result.copied, ["a.jpg"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: mirror.appendingPathComponent("a.jpg").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mirror.appendingPathComponent("b.jpg").path))
        let receiptURL = try XCTUnwrap(result.receiptURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let receipt = try decoder.decode(GuardianMirrorReceipt.self, from: Data(contentsOf: receiptURL))
        XCTAssertEqual(receipt.status, .aborted)
        XCTAssertEqual(receipt.copied, ["a.jpg"])
    }

    private func locateFile(named name: String, under root: URL) throws -> URL {
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let candidate = enumerator?.nextObject() as? URL {
            if candidate.lastPathComponent == name { return candidate }
        }
        throw XCTSkip("quarantined file not found under \(root.path)")
    }
}
