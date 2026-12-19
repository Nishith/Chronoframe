import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreGuardianRestoreExecutorTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("GuardianRestoreExecutorTests-\(UUID().uuidString)", isDirectory: true)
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
        restorable: [GuardianRestoreAction]
    ) -> GuardianRestorePlan {
        GuardianRestorePlan(
            libraryRoot: library.path,
            mirrorRoot: mirror.path,
            restorable: restorable,
            blocked: []
        )
    }

    private func locate(prefix: String, ext: String, under root: URL) throws -> URL {
        let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
        for name in contents where name.hasPrefix(prefix) && name.hasSuffix(ext) {
            return root.appendingPathComponent(name)
        }
        throw XCTSkip("no \(prefix)*\(ext) found under \(root.path)")
    }

    private func locateFile(named name: String, under root: URL) -> URL? {
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let candidate = enumerator?.nextObject() as? URL {
            if candidate.lastPathComponent == name { return candidate }
        }
        return nil
    }

    // AGENTS-INVARIANT: 25
    func testRestoresCorruptPrimaryFromVerifiedMirrorAndQuarantinesTheOriginal() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "2024/04/30/a.jpg"

        // The primary is rotten; the mirror still holds the good, trusted bytes.
        try write("rotten-bytes", to: library.appendingPathComponent(relative))
        try write("good-bytes", to: mirror.appendingPathComponent(relative))
        let trusted = try FileIdentityHasher().hashIdentity(at: mirror.appendingPathComponent(relative))
        let currentPrimary = try FileIdentityHasher().hashIdentity(at: library.appendingPathComponent(relative))

        let result = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(
                    relativePath: relative,
                    trustedIdentity: trusted,
                    reason: .primaryCorrupt,
                    expectedCurrentPrimaryIdentity: currentPrimary
                ),
            ]),
            selectedPaths: [relative],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertEqual(result.restored, [relative])
        XCTAssertTrue(result.blockedAtCommit.isEmpty)

        // The primary now holds the trusted mirror bytes.
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(relative)), Data("good-bytes".utf8))

        // The corrupt original was preserved in a same-directory quarantine, never erased.
        let quarantineRoot = library.appendingPathComponent(GuardianRestoreExecutor.quarantineDirectoryName)
        let quarantined = try XCTUnwrap(locateFile(named: "a.jpg", under: quarantineRoot))
        XCTAssertEqual(try Data(contentsOf: quarantined), Data("rotten-bytes".utf8))

        // The receipt lives in the state directory (Application Support), not the library.
        let receiptURL = try XCTUnwrap(result.receiptURL)
        XCTAssertTrue(receiptURL.path.hasPrefix(state.path))
    }

    func testRestoresMissingPrimaryFromVerifiedMirror() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "gone.jpg"

        try write("recovered", to: mirror.appendingPathComponent(relative))
        let trusted = try FileIdentityHasher().hashIdentity(at: mirror.appendingPathComponent(relative))

        let result = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(relativePath: relative, trustedIdentity: trusted, reason: .primaryMissing),
            ]),
            selectedPaths: [relative],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertEqual(result.restored, [relative])
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(relative)), Data("recovered".utf8))
    }

    func testRefusesWhenMirrorNoLongerMatchesTrustedDigestAtCommit() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "a.jpg"

        try write("rotten", to: library.appendingPathComponent(relative))
        try write("mirror-also-changed", to: mirror.appendingPathComponent(relative))
        // The trusted identity the plan carries no longer matches the mirror bytes on disk.
        let trusted = FileIdentity(size: 4, digest: "trusted-but-gone")
        let currentPrimary = try FileIdentityHasher().hashIdentity(at: library.appendingPathComponent(relative))

        let result = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(
                    relativePath: relative,
                    trustedIdentity: trusted,
                    reason: .primaryCorrupt,
                    expectedCurrentPrimaryIdentity: currentPrimary
                ),
            ]),
            selectedPaths: [relative],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertTrue(result.restored.isEmpty)
        XCTAssertEqual(result.blockedAtCommit.first?.reason, .mirrorChangedSincePlanning)
        // The rotten primary is left exactly as it was — never overwritten from an unverified mirror.
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(relative)), Data("rotten".utf8))
    }

    func testRefusesToOverwriteAPrimaryThatReappearedAfterAMissingPlan() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "gone.jpg"

        try write("mirror-copy", to: mirror.appendingPathComponent(relative))
        let trusted = try FileIdentityHasher().hashIdentity(at: mirror.appendingPathComponent(relative))
        // The primary was planned as missing but has reappeared on disk since planning.
        try write("reappeared", to: library.appendingPathComponent(relative))

        let result = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(relativePath: relative, trustedIdentity: trusted, reason: .primaryMissing),
            ]),
            selectedPaths: [relative],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertTrue(result.restored.isEmpty)
        XCTAssertEqual(result.blockedAtCommit.first?.reason, .primaryReappeared)
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(relative)), Data("reappeared".utf8))
    }

    func testRefusesWhenCorruptPrimaryChangedAgainSincePlanning() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "a.jpg"

        try write("good-bytes", to: mirror.appendingPathComponent(relative))
        let trusted = try FileIdentityHasher().hashIdentity(at: mirror.appendingPathComponent(relative))
        // Plan expected one corrupt identity, but the primary has changed to something else.
        try write("now-different", to: library.appendingPathComponent(relative))
        let stalePrimary = FileIdentity(size: 3, digest: "what-we-planned-for")

        let result = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(
                    relativePath: relative,
                    trustedIdentity: trusted,
                    reason: .primaryCorrupt,
                    expectedCurrentPrimaryIdentity: stalePrimary
                ),
            ]),
            selectedPaths: [relative],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertTrue(result.restored.isEmpty)
        XCTAssertEqual(result.blockedAtCommit.first?.reason, .primaryChangedSincePlanning)
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(relative)), Data("now-different".utf8))
    }

    func testOnlySelectedPathsAreRestored() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")

        try write("rot-a", to: library.appendingPathComponent("a.jpg"))
        try write("good-a", to: mirror.appendingPathComponent("a.jpg"))
        try write("rot-b", to: library.appendingPathComponent("b.jpg"))
        try write("good-b", to: mirror.appendingPathComponent("b.jpg"))
        let hasher = FileIdentityHasher()

        let result = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(
                    relativePath: "a.jpg",
                    trustedIdentity: try hasher.hashIdentity(at: mirror.appendingPathComponent("a.jpg")),
                    reason: .primaryCorrupt,
                    expectedCurrentPrimaryIdentity: try hasher.hashIdentity(at: library.appendingPathComponent("a.jpg"))
                ),
                GuardianRestoreAction(
                    relativePath: "b.jpg",
                    trustedIdentity: try hasher.hashIdentity(at: mirror.appendingPathComponent("b.jpg")),
                    reason: .primaryCorrupt,
                    expectedCurrentPrimaryIdentity: try hasher.hashIdentity(at: library.appendingPathComponent("b.jpg"))
                ),
            ]),
            selectedPaths: ["a.jpg"],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertEqual(result.restored, ["a.jpg"])
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent("a.jpg")), Data("good-a".utf8))
        // The unselected file is untouched.
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent("b.jpg")), Data("rot-b".utf8))
    }

    func testRecoveryRollsBackAnOriginalQuarantinedBeforeInstall() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "2024/04/30/a.jpg"

        try write("rotten-bytes", to: library.appendingPathComponent(relative))
        try write("good-bytes", to: mirror.appendingPathComponent(relative))
        let hasher = FileIdentityHasher()
        let trusted = try hasher.hashIdentity(at: mirror.appendingPathComponent(relative))
        let currentPrimary = try hasher.hashIdentity(at: library.appendingPathComponent(relative))

        let executor = GuardianRestoreExecutor()
        let action = GuardianRestoreAction(
            relativePath: relative,
            trustedIdentity: trusted,
            reason: .primaryCorrupt,
            expectedCurrentPrimaryIdentity: currentPrimary
        )

        // Simulate a crash immediately after the original is quarantined but before
        // the replacement is installed.
        struct SimulatedCrash: Error {}
        XCTAssertThrowsError(
            try executor.execute(
                plan: plan(library: library, mirror: mirror, restorable: [action]),
                selectedPaths: [relative],
                libraryRoot: library,
                mirrorRoot: mirror,
                stateDirectory: state,
                afterState: { restoreState, _ in
                    if restoreState == .originalQuarantined { throw SimulatedCrash() }
                }
            )
        )

        // Mid-crash the library is left without the primary (moved to quarantine).
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent(relative).path))

        // Recovery rolls the quarantined original back into place so the library is
        // never left missing after an interrupted restore.
        let journalURL = try locate(prefix: "guardian_restore_journal_", ext: ".jsonl", under: state)
        let rolledBack = try executor.recover(journalURL: journalURL, libraryRoot: library)
        XCTAssertEqual(rolledBack, [relative])
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(relative)), Data("rotten-bytes".utf8))
    }

    // AGENTS-INVARIANT: 25
    func testCancelledRestoreStampsReceiptAborted() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "a.jpg"
        try write("good-bytes", to: mirror.appendingPathComponent(relative))
        let trusted = try FileIdentityHasher().hashIdentity(at: mirror.appendingPathComponent(relative))

        let result = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(relativePath: relative, trustedIdentity: trusted, reason: .primaryMissing),
            ]),
            selectedPaths: [relative],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state,
            isCancelled: { true }
        )

        XCTAssertTrue(result.restored.isEmpty)
        let receiptURL = try XCTUnwrap(result.receiptURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let receipt = try decoder.decode(GuardianRestoreReceipt.self, from: Data(contentsOf: receiptURL))
        XCTAssertEqual(receipt.status, .aborted)
    }

    // AGENTS-INVARIANT: 25
    func testTwoRestoresInSameSecondDoNotCollideInQuarantine() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "a.jpg"
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        try write("good-bytes", to: mirror.appendingPathComponent(relative))
        let hasher = FileIdentityHasher()
        let trusted = try hasher.hashIdentity(at: mirror.appendingPathComponent(relative))

        try write("rot-1", to: library.appendingPathComponent(relative))
        let rot1 = try hasher.hashIdentity(at: library.appendingPathComponent(relative))
        let first = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(
                    relativePath: relative,
                    trustedIdentity: trusted,
                    reason: .primaryCorrupt,
                    expectedCurrentPrimaryIdentity: rot1
                ),
            ]),
            selectedPaths: [relative],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state,
            now: fixedNow
        )
        XCTAssertEqual(first.restored, [relative])

        // Second corrupt restore at the exact same second must not collide in quarantine.
        try write("rot-2", to: library.appendingPathComponent(relative))
        let rot2 = try hasher.hashIdentity(at: library.appendingPathComponent(relative))
        let second = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(
                    relativePath: relative,
                    trustedIdentity: trusted,
                    reason: .primaryCorrupt,
                    expectedCurrentPrimaryIdentity: rot2
                ),
            ]),
            selectedPaths: [relative],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state,
            now: fixedNow
        )
        XCTAssertEqual(second.restored, [relative])
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(relative)), Data("good-bytes".utf8))
    }

    // AGENTS-INVARIANT: 25
    func testPrimaryIsNotQuarantinedWhenCopyFails() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "a.jpg"
        try write("rotten-bytes", to: library.appendingPathComponent(relative))
        try write("good-bytes", to: mirror.appendingPathComponent(relative))
        let hasher = FileIdentityHasher()
        let trusted = try hasher.hashIdentity(at: mirror.appendingPathComponent(relative))
        let currentPrimary = try hasher.hashIdentity(at: library.appendingPathComponent(relative))

        let savedFull = ReceiptDurability.fullFsyncProvider
        defer { ReceiptDurability.fullFsyncProvider = savedFull }
        ReceiptDurability.fullFsyncProvider = { fd in
            var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(fd, F_GETPATH, &pathBuf) == 0 {
                let path = String(decoding: pathBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if path.contains(".guardian_restore_tmp_") {
                    errno = EIO
                    return -1
                }
            }
            return fcntl(fd, F_FULLFSYNC)
        }

        let result = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(
                    relativePath: relative,
                    trustedIdentity: trusted,
                    reason: .primaryCorrupt,
                    expectedCurrentPrimaryIdentity: currentPrimary
                ),
            ]),
            selectedPaths: [relative],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertTrue(result.restored.isEmpty)
        XCTAssertEqual(result.blockedAtCommit.first?.reason, .ioError)
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(relative)), Data("rotten-bytes".utf8))
        let quarantineRoot = library.appendingPathComponent(GuardianRestoreExecutor.quarantineDirectoryName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: quarantineRoot.path), "primary must not be moved to quarantine before replacement copy+verify succeeds")
    }

    // AGENTS-INVARIANT: 25
    func testRefusesDanglingSymlinkAtMissingPrimaryAndSymlinkParentAtCorruptPrimary() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let outside = try dir("outside")
        let hasher = FileIdentityHasher()

        // Case 1: dangling symlink at a planned-missing primary must be treated as primaryReappeared.
        try write("good-bytes", to: mirror.appendingPathComponent("missing.jpg"))
        let missingTrusted = try hasher.hashIdentity(at: mirror.appendingPathComponent("missing.jpg"))
        try FileManager.default.createSymbolicLink(
            atPath: library.appendingPathComponent("missing.jpg").path,
            withDestinationPath: outside.appendingPathComponent("nonexistent.jpg").path
        )

        // Case 2: symlinked parent directory under library pointing outside must be refused for primaryCorrupt.
        try write("rotten", to: outside.appendingPathComponent("evil.jpg"))
        try write("good-evil", to: mirror.appendingPathComponent("sub/evil.jpg"))
        let evilTrusted = try hasher.hashIdentity(at: mirror.appendingPathComponent("sub/evil.jpg"))
        let evilOutsideIdentity = try hasher.hashIdentity(at: outside.appendingPathComponent("evil.jpg"))
        try FileManager.default.createSymbolicLink(
            atPath: library.appendingPathComponent("sub").path,
            withDestinationPath: outside.path
        )

        let result = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(relativePath: "missing.jpg", trustedIdentity: missingTrusted, reason: .primaryMissing),
                GuardianRestoreAction(
                    relativePath: "sub/evil.jpg",
                    trustedIdentity: evilTrusted,
                    reason: .primaryCorrupt,
                    expectedCurrentPrimaryIdentity: evilOutsideIdentity
                ),
            ]),
            selectedPaths: ["missing.jpg", "sub/evil.jpg"],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertTrue(result.restored.isEmpty)
        XCTAssertEqual(
            result.blockedAtCommit.first(where: { $0.relativePath == "missing.jpg" })?.reason,
            .primaryReappeared
        )
        XCTAssertEqual(
            result.blockedAtCommit.first(where: { $0.relativePath == "sub/evil.jpg" })?.reason,
            .primaryChangedSincePlanning
        )
        XCTAssertEqual(try Data(contentsOf: outside.appendingPathComponent("evil.jpg")), Data("rotten".utf8))
    }

    // AGENTS-INVARIANT: 25
    func testSubsequentExecuteAutomaticallyRecoversInterruptedRestoreJournal() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "2024/04/30/a.jpg"
        try write("rotten-bytes", to: library.appendingPathComponent(relative))
        try write("good-bytes", to: mirror.appendingPathComponent(relative))
        let hasher = FileIdentityHasher()
        let trusted = try hasher.hashIdentity(at: mirror.appendingPathComponent(relative))
        let currentPrimary = try hasher.hashIdentity(at: library.appendingPathComponent(relative))

        let executor = GuardianRestoreExecutor()
        let action = GuardianRestoreAction(
            relativePath: relative,
            trustedIdentity: trusted,
            reason: .primaryCorrupt,
            expectedCurrentPrimaryIdentity: currentPrimary
        )

        struct SimulatedCrash: Error {}
        XCTAssertThrowsError(
            try executor.execute(
                plan: plan(library: library, mirror: mirror, restorable: [action]),
                selectedPaths: [relative],
                libraryRoot: library,
                mirrorRoot: mirror,
                stateDirectory: state,
                afterState: { restoreState, _ in
                    if restoreState == .originalQuarantined { throw SimulatedCrash() }
                }
            )
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent(relative).path))

        // Running execute again (even with an empty selection) must automatically run
        // recovery under the lock and roll back the quarantined original + mark prior receipt aborted.
        _ = try executor.execute(
            plan: plan(library: library, mirror: mirror, restorable: []),
            selectedPaths: [],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(relative)), Data("rotten-bytes".utf8))
        let receipts = try FileManager.default.contentsOfDirectory(atPath: state.path)
            .filter { $0.hasPrefix("guardian_restore_receipt_") && $0.hasSuffix(".json") }
            .sorted()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let statuses = try receipts.map { name in
            try decoder.decode(GuardianRestoreReceipt.self, from: Data(contentsOf: state.appendingPathComponent(name))).status
        }
        XCTAssertTrue(statuses.contains(.aborted), "interrupted pending receipt should be reconciled to aborted, got \(statuses)")
        XCTAssertFalse(statuses.contains(.pending), "no pending receipt should remain after recovery, got \(statuses)")
    }

    // AGENTS-INVARIANT: 25
    func testRecoveryHandlesCrashBetweenQuarantineMoveAndOriginalQuarantinedJournalEntry() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "2024/04/30/a.jpg"
        try write("rotten-bytes", to: library.appendingPathComponent(relative))
        try write("good-bytes", to: mirror.appendingPathComponent(relative))
        let hasher = FileIdentityHasher()
        let trusted = try hasher.hashIdentity(at: mirror.appendingPathComponent(relative))
        let currentPrimary = try hasher.hashIdentity(at: library.appendingPathComponent(relative))

        struct SimulatedCrashBeforeJournal: Error {}
        var executor = GuardianRestoreExecutor()
        executor.afterQuarantineBeforeJournal = { _ in throw SimulatedCrashBeforeJournal() }

        XCTAssertThrowsError(
            try executor.execute(
                plan: plan(library: library, mirror: mirror, restorable: [
                    GuardianRestoreAction(
                        relativePath: relative,
                        trustedIdentity: trusted,
                        reason: .primaryCorrupt,
                        expectedCurrentPrimaryIdentity: currentPrimary
                    ),
                ]),
                selectedPaths: [relative],
                libraryRoot: library,
                mirrorRoot: mirror,
                stateDirectory: state
            )
        )

        // Primary was moved to quarantine before `.originalQuarantined` was written.
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent(relative).path))

        // Recovery must still locate the pre-journaled quarantine path from `.intentRecorded`
        // and roll the original back into place.
        let journalURL = try locate(prefix: "guardian_restore_journal_", ext: ".jsonl", under: state)
        let rolledBack = try GuardianRestoreExecutor().recover(journalURL: journalURL, libraryRoot: library)
        XCTAssertEqual(rolledBack, [relative])
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(relative)), Data("rotten-bytes".utf8))

        // Subsequent recovery call is idempotent.
        let secondPass = try GuardianRestoreExecutor().recover(journalURL: journalURL, libraryRoot: library)
        XCTAssertTrue(secondPass.isEmpty)
    }

    // AGENTS-INVARIANT: 25
    func testRollbackFailureThrowsInsteadOfSwallowingAndLeavesRecoverableJournal() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "a.jpg"
        try write("rotten-bytes", to: library.appendingPathComponent(relative))
        try write("good-bytes", to: mirror.appendingPathComponent(relative))
        let hasher = FileIdentityHasher()
        let trusted = try hasher.hashIdentity(at: mirror.appendingPathComponent(relative))
        let currentPrimary = try hasher.hashIdentity(at: library.appendingPathComponent(relative))

        struct SimulatedRenameFailure: Error {}
        var executor = GuardianRestoreExecutor()
        executor.beforeInstallRename = { _, _ in throw SimulatedRenameFailure() }
        executor.beforeRollbackRename = { _, _ in throw SimulatedRenameFailure() }

        XCTAssertThrowsError(
            try executor.execute(
                plan: plan(library: library, mirror: mirror, restorable: [
                    GuardianRestoreAction(
                        relativePath: relative,
                        trustedIdentity: trusted,
                        reason: .primaryCorrupt,
                        expectedCurrentPrimaryIdentity: currentPrimary
                    ),
                ]),
                selectedPaths: [relative],
                libraryRoot: library,
                mirrorRoot: mirror,
                stateDirectory: state
            )
        ) { error in
            guard case let GuardianRestoreExecutorError.rollbackFailed(path, _) = error else {
                return XCTFail("expected GuardianRestoreExecutorError.rollbackFailed, got \(error)")
            }
            XCTAssertEqual(path, relative)
        }

        // Recovery still rolls back the quarantined original once the transient failure clears.
        let rolledBack = try GuardianRestoreExecutor().recoverPendingRestores(in: state, libraryRoot: library)
        XCTAssertEqual(rolledBack, [relative])
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(relative)), Data("rotten-bytes".utf8))
    }

    // AGENTS-INVARIANT: 25
    func testDirectSymlinkAtPrimaryURLIsRefusedEvenWhenTargetMatchesExpectedIdentity() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let outside = try dir("outside")

        let outsideTarget = outside.appendingPathComponent("victim.jpg")
        try write("rotten-outside", to: outsideTarget)
        try write("good-bytes", to: mirror.appendingPathComponent("a.jpg"))
        let hasher = FileIdentityHasher()
        let trusted = try hasher.hashIdentity(at: mirror.appendingPathComponent("a.jpg"))
        let victimIdentity = try hasher.hashIdentity(at: outsideTarget)

        let symlinkPrimary = library.appendingPathComponent("a.jpg")
        try FileManager.default.createSymbolicLink(atPath: symlinkPrimary.path, withDestinationPath: outsideTarget.path)

        let result = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(
                    relativePath: "a.jpg",
                    trustedIdentity: trusted,
                    reason: .primaryCorrupt,
                    expectedCurrentPrimaryIdentity: victimIdentity
                ),
            ]),
            selectedPaths: ["a.jpg"],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertTrue(result.restored.isEmpty)
        XCTAssertEqual(result.blockedAtCommit.first?.reason, .primaryChangedSincePlanning)
        XCTAssertEqual(try Data(contentsOf: outsideTarget), Data("rotten-outside".utf8))
    }

    // AGENTS-INVARIANT: 25
    func testRecoverRejectsPathEscapeOutsideQuarantineAndExistingPrimary() throws {
        let library = try dir("library")
        let state = try dir("state")
        let outside = try dir("outside")

        // Plant a decoy outside quarantine, an existing primary, and a valid quarantined file.
        let outsideFile = outside.appendingPathComponent("decoy.jpg")
        try write("decoy", to: outsideFile)

        let existingPrimary = library.appendingPathComponent("occupied.jpg")
        try write("live-primary", to: existingPrimary)
        let occupiedQuarantine = library
            .appendingPathComponent(GuardianRestoreExecutor.quarantineDirectoryName)
            .appendingPathComponent("run-1/occupied.jpg")
        try write("old-quarantined", to: occupiedQuarantine)

        let escapeQuarantine = library
            .appendingPathComponent(GuardianRestoreExecutor.quarantineDirectoryName)
            .appendingPathComponent("run-1/escape.jpg")
        try write("escape-bytes", to: escapeQuarantine)

        let journalURL = state.appendingPathComponent("guardian_restore_journal_20240101_000000_test.jsonl")
        let entries = """
        {"quarantinePath":"\(outsideFile.path)","relativePath":"from-outside.jpg","state":"originalQuarantined"}
        {"quarantinePath":"\(escapeQuarantine.path)","relativePath":"../escaped.jpg","state":"originalQuarantined"}
        {"quarantinePath":"\(occupiedQuarantine.path)","relativePath":"occupied.jpg","state":"originalQuarantined"}
        """
        try Data((entries + "\n").utf8).write(to: journalURL)

        let rolledBack = try GuardianRestoreExecutor().recover(journalURL: journalURL, libraryRoot: library)
        XCTAssertTrue(rolledBack.isEmpty, "unsafe or occupied entries must never be moved by recovery")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent("from-outside.jpg").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("escaped.jpg").path))
        XCTAssertEqual(try Data(contentsOf: existingPrimary), Data("live-primary".utf8))
    }

    // AGENTS-INVARIANT: 25
    // AGENTS-INVARIANT: 28
    func testRemoteRestoreFallsBackToFsyncWhileLocalRestoreDoesNot() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        try write("good-bytes", to: mirror.appendingPathComponent("a.jpg"))
        let trusted = try FileIdentityHasher().hashIdentity(at: mirror.appendingPathComponent("a.jpg"))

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
            func reset() { lock.lock(); count = 0; lock.unlock() }
        }
        let plainCalls = Counter()

        // Negative (local): F_FULLFSYNC ENOTSUP on temp file must NOT fall back to fsync.
        ReceiptDurability.remotePolicyProvider = { _ in
            NASRemoteCopyPolicy(isRemote: false, volume: NASVolumeObservation(
                kind: .local, fileSystemType: "apfs", mountPoint: "/",
                serverHost: nil, shareName: nil, fileSystemID: 1, observedPath: "/"
            ))
        }
        ReceiptDurability.fullFsyncProvider = { fd in
            var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(fd, F_GETPATH, &pathBuf) == 0 {
                let path = String(decoding: pathBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if path.contains(".guardian_restore_tmp_") {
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

        let localResult = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(relativePath: "a.jpg", trustedIdentity: trusted, reason: .primaryMissing),
            ]),
            selectedPaths: ["a.jpg"],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )
        XCTAssertTrue(localResult.restored.isEmpty)
        XCTAssertEqual(localResult.blockedAtCommit.first?.reason, .ioError)
        XCTAssertEqual(plainCalls.count, 0)

        // Positive (remote): F_FULLFSYNC ENOTSUP falls back to fsync and restores cleanly.
        ReceiptDurability.remotePolicyProvider = { _ in
            NASRemoteCopyPolicy(isRemote: true, volume: NASVolumeObservation(
                kind: .remote, fileSystemType: "smbfs", mountPoint: "/Volumes/nas",
                serverHost: "nas.local", shareName: "photos", fileSystemID: 7, observedPath: "/Volumes/nas"
            ))
        }
        ReceiptDurability.fullFsyncProvider = { _ in
            errno = ENOTSUP
            return -1
        }
        let remoteResult = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(relativePath: "a.jpg", trustedIdentity: trusted, reason: .primaryMissing),
            ]),
            selectedPaths: ["a.jpg"],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )
        XCTAssertEqual(remoteResult.restored, ["a.jpg"])
        XCTAssertGreaterThan(plainCalls.count, 0)
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent("a.jpg")), Data("good-bytes".utf8))
    }

    // AGENTS-INVARIANT: 25
    func testPartialCancellationRecordsRestoredItemsAndAbortedStatus() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        try write("one", to: mirror.appendingPathComponent("a.jpg"))
        try write("two", to: mirror.appendingPathComponent("b.jpg"))
        let hasher = FileIdentityHasher()
        let idA = try hasher.hashIdentity(at: mirror.appendingPathComponent("a.jpg"))
        let idB = try hasher.hashIdentity(at: mirror.appendingPathComponent("b.jpg"))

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

        let result = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(relativePath: "a.jpg", trustedIdentity: idA, reason: .primaryMissing),
                GuardianRestoreAction(relativePath: "b.jpg", trustedIdentity: idB, reason: .primaryMissing),
            ]),
            selectedPaths: ["a.jpg", "b.jpg"],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state,
            isCancelled: { gate.shouldCancel() }
        )

        XCTAssertEqual(result.restored, ["a.jpg"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.appendingPathComponent("a.jpg").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent("b.jpg").path))
        let receiptURL = try XCTUnwrap(result.receiptURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let receipt = try decoder.decode(GuardianRestoreReceipt.self, from: Data(contentsOf: receiptURL))
        XCTAssertEqual(receipt.status, .aborted)
        XCTAssertEqual(receipt.restored, ["a.jpg"])
    }

    private func corruptRestoreFixture(
        relative: String
    ) throws -> (library: URL, mirror: URL, state: URL, plan: GuardianRestorePlan) {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        try write("rotten-bytes", to: library.appendingPathComponent(relative))
        try write("good-bytes", to: mirror.appendingPathComponent(relative))
        let hasher = FileIdentityHasher()
        let trusted = try hasher.hashIdentity(at: mirror.appendingPathComponent(relative))
        let currentPrimary = try hasher.hashIdentity(at: library.appendingPathComponent(relative))
        let restorePlan = plan(library: library, mirror: mirror, restorable: [
            GuardianRestoreAction(
                relativePath: relative,
                trustedIdentity: trusted,
                reason: .primaryCorrupt,
                expectedCurrentPrimaryIdentity: currentPrimary
            ),
        ])
        return (library, mirror, state, restorePlan)
    }

    private func restoreTempNames(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix(".guardian_restore_tmp_") }
    }

    // AGENTS-INVARIANT: 25
    func testJournalFailureAfterQuarantinePutsOriginalBackImmediately() throws {
        let relative = "2024/04/30/a.jpg"
        let fixture = try corruptRestoreFixture(relative: relative)
        let stateDirectory = fixture.state

        // A real journal failure (not a simulated crash): make the journal read-only
        // once the original has been quarantined, so the `.originalQuarantined`
        // append fails.
        var executor = GuardianRestoreExecutor()
        executor.afterQuarantineBeforeJournal = { _ in
            for name in try FileManager.default.contentsOfDirectory(atPath: stateDirectory.path)
            where name.hasPrefix("guardian_restore_journal_") {
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o444],
                    ofItemAtPath: stateDirectory.appendingPathComponent(name).path
                )
            }
        }

        XCTAssertThrowsError(
            try executor.execute(
                plan: fixture.plan,
                selectedPaths: [relative],
                libraryRoot: fixture.library,
                mirrorRoot: fixture.mirror,
                stateDirectory: fixture.state
            )
        )

        // The original is back in the library straight away, not left in quarantine
        // until the next restore or launch.
        let primary = fixture.library.appendingPathComponent(relative)
        XCTAssertEqual(try Data(contentsOf: primary), Data("rotten-bytes".utf8))
        let quarantine = fixture.library.appendingPathComponent(GuardianRestoreExecutor.quarantineDirectoryName)
        XCTAssertNil(locateFile(named: "a.jpg", under: quarantine))
        XCTAssertEqual(try restoreTempNames(in: primary.deletingLastPathComponent()), [])
    }

    // AGENTS-INVARIANT: 25
    func testRecoveryRemovesReplacementTempLeftByCrashBeforeIntent() throws {
        let relative = "2024/04/30/a.jpg"
        let fixture = try corruptRestoreFixture(relative: relative)
        let folder = fixture.library.appendingPathComponent(relative).deletingLastPathComponent()

        struct SimulatedCrash: Error {}
        var executor = GuardianRestoreExecutor()
        executor.afterStagingBeforeIntent = { _ in throw SimulatedCrash() }

        XCTAssertThrowsError(
            try executor.execute(
                plan: fixture.plan,
                selectedPaths: [relative],
                libraryRoot: fixture.library,
                mirrorRoot: fixture.mirror,
                stateDirectory: fixture.state
            )
        )
        // The crash left a full-size hidden replacement copy in the library.
        XCTAssertEqual(try restoreTempNames(in: folder).count, 1)

        let rolledBack = try GuardianRestoreExecutor().recoverPendingRestores(
            in: fixture.state,
            libraryRoot: fixture.library
        )
        XCTAssertEqual(rolledBack, [])
        XCTAssertEqual(try restoreTempNames(in: folder), [])
        // The library file itself was never touched.
        XCTAssertEqual(
            try Data(contentsOf: fixture.library.appendingPathComponent(relative)),
            Data("rotten-bytes".utf8)
        )
    }

    // AGENTS-INVARIANT: 25
    func testRecoveryLeavesAUserFileWithTheTempPrefixAloneWhenNoJournalNamesIt() throws {
        let relative = "a.jpg"
        let fixture = try corruptRestoreFixture(relative: relative)
        let lookalike = fixture.library.appendingPathComponent(".guardian_restore_tmp_not-ours")
        try write("user-bytes", to: lookalike)

        _ = try GuardianRestoreExecutor().execute(
            plan: fixture.plan,
            selectedPaths: [relative],
            libraryRoot: fixture.library,
            mirrorRoot: fixture.mirror,
            stateDirectory: fixture.state
        )
        _ = try GuardianRestoreExecutor().recoverPendingRestores(in: fixture.state, libraryRoot: fixture.library)

        XCTAssertEqual(try Data(contentsOf: lookalike), Data("user-bytes".utf8))
        XCTAssertEqual(
            try Data(contentsOf: fixture.library.appendingPathComponent(relative)),
            Data("good-bytes".utf8)
        )
    }

    // AGENTS-INVARIANT: 25
    func testPrimaryEditedWhileReplacementIsStagedIsPutBackAndRefused() throws {
        let relative = "2024/04/30/a.jpg"
        let fixture = try corruptRestoreFixture(relative: relative)
        let primary = fixture.library.appendingPathComponent(relative)

        // Another app saves a new version of the file while the replacement is being
        // copied from the mirror, after the pre-staging check passed.
        var executor = GuardianRestoreExecutor()
        executor.afterStagingBeforeIntent = { _ in
            try Data("edited-by-user".utf8).write(to: primary)
        }

        let result = try executor.execute(
            plan: fixture.plan,
            selectedPaths: [relative],
            libraryRoot: fixture.library,
            mirrorRoot: fixture.mirror,
            stateDirectory: fixture.state
        )

        XCTAssertEqual(result.restored, [])
        XCTAssertEqual(result.blockedAtCommit, [
            GuardianRestoreCommitBlock(relativePath: relative, reason: .primaryChangedSincePlanning),
        ])
        // The user's edit is back in place, not displaced into quarantine.
        XCTAssertEqual(try Data(contentsOf: primary), Data("edited-by-user".utf8))
        let quarantine = fixture.library.appendingPathComponent(GuardianRestoreExecutor.quarantineDirectoryName)
        XCTAssertNil(locateFile(named: "a.jpg", under: quarantine))
        XCTAssertEqual(try restoreTempNames(in: primary.deletingLastPathComponent()), [])
        // Nothing is left for recovery to undo.
        XCTAssertEqual(try GuardianRestoreExecutor().recoverPendingRestores(in: fixture.state, libraryRoot: fixture.library), [])
        XCTAssertEqual(try Data(contentsOf: primary), Data("edited-by-user".utf8))
    }

    // AGENTS-INVARIANT: 25
    func testRestoredFileKeepsTheMirrorCopysDatesPermissionsAndFinderTags() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "2019/07/04/a.jpg"
        let mirrorFile = mirror.appendingPathComponent(relative)
        try write("good-bytes", to: mirrorFile)
        let created = Date(timeIntervalSince1970: 1_262_304_000)
        let modified = Date(timeIntervalSince1970: 1_562_241_600)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644, .modificationDate: modified, .creationDate: created],
            ofItemAtPath: mirrorFile.path
        )
        let tagName = "com.apple.metadata:_kMDItemUserTags"
        let tagValue = Data("bplist-tags-Red".utf8)
        XCTAssertEqual(tagValue.withUnsafeBytes { setxattr(mirrorFile.path, tagName, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }, 0)
        let trusted = try FileIdentityHasher().hashIdentity(at: mirrorFile)

        let result = try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(relativePath: relative, trustedIdentity: trusted, reason: .primaryMissing),
            ]),
            selectedPaths: [relative],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )

        XCTAssertEqual(result.restored, [relative])
        let restored = library.appendingPathComponent(relative)
        let attributes = try FileManager.default.attributesOfItem(atPath: restored.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o644)
        let restoredModified = try XCTUnwrap(attributes[.modificationDate] as? Date)
        XCTAssertEqual(restoredModified.timeIntervalSince1970, modified.timeIntervalSince1970, accuracy: 1)
        let restoredCreated = try XCTUnwrap(attributes[.creationDate] as? Date)
        XCTAssertEqual(restoredCreated.timeIntervalSince1970, created.timeIntervalSince1970, accuracy: 1)
        var buffer = [UInt8](repeating: 0, count: 256)
        let length = getxattr(restored.path, tagName, &buffer, buffer.count, 0, XATTR_NOFOLLOW)
        XCTAssertEqual(length, tagValue.count, "Finder tags must come back with the restored file")
        if length > 0 { XCTAssertEqual(Data(buffer.prefix(length)), tagValue) }
    }

    private func restoreOne(_ relative: String, library: URL, mirror: URL, state: URL) throws -> GuardianRestoreExecutionResult {
        let trusted = try FileIdentityHasher().hashIdentity(at: mirror.appendingPathComponent(relative))
        return try GuardianRestoreExecutor().execute(
            plan: plan(library: library, mirror: mirror, restorable: [
                GuardianRestoreAction(relativePath: relative, trustedIdentity: trusted, reason: .primaryMissing),
            ]),
            selectedPaths: [relative],
            libraryRoot: library,
            mirrorRoot: mirror,
            stateDirectory: state
        )
    }

    // AGENTS-INVARIANT: 25
    func testRestoreDropsTheMirrorCopysSpecialBitsGroupWriteAndACL() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "2019/07/04/a.jpg"
        let mirrorFile = mirror.appendingPathComponent(relative)
        try write("good-bytes", to: mirrorFile)
        XCTAssertEqual(chmod(mirrorFile.path, 0o4777), 0)
        let addACL = Process()
        addACL.executableURL = URL(fileURLWithPath: "/bin/chmod")
        addACL.arguments = ["+a", "everyone allow write", mirrorFile.path]
        try addACL.run()
        addACL.waitUntilExit()
        XCTAssertEqual(addACL.terminationStatus, 0)

        let result = try restoreOne(relative, library: library, mirror: mirror, state: state)

        XCTAssertEqual(result.restored, [relative])
        let restored = library.appendingPathComponent(relative)
        var st = stat()
        XCTAssertEqual(lstat(restored.path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o7777, 0o755, "No setuid bit and no group or other write on a restored file")
        let acl = acl_get_file(restored.path, ACL_TYPE_EXTENDED)
        if let acl { acl_free(UnsafeMutableRawPointer(acl)) }
        XCTAssertNil(acl, "The mirror's ACL must not be copied into the library")
    }

    // AGENTS-INVARIANT: 25
    func testRestoreDoesNotGiveTheFileA1970CreationDateWhenTheMirrorHasNone() throws {
        let library = try dir("library")
        let mirror = try dir("mirror")
        let state = try dir("state")
        let relative = "2019/07/04/a.jpg"
        let mirrorFile = mirror.appendingPathComponent(relative)
        try write("good-bytes", to: mirrorFile)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: mirrorFile.path)
        var mirrorStat = stat()
        XCTAssertEqual(lstat(mirrorFile.path, &mirrorStat), 0)
        XCTAssertEqual(mirrorStat.st_birthtimespec.tv_sec, 0, "Fixture: the mirror reports no creation date")

        let result = try restoreOne(relative, library: library, mirror: mirror, state: state)

        XCTAssertEqual(result.restored, [relative])
        let attributes = try FileManager.default.attributesOfItem(atPath: library.appendingPathComponent(relative).path)
        let created = try XCTUnwrap(attributes[.creationDate] as? Date)
        XCTAssertGreaterThan(created.timeIntervalSince1970, 1_000_000_000)
    }

    func testRestoredModeKeepsOwnerAccessAndIgnoresVolumesWithoutPermissions() {
        XCTAssertEqual(GuardianFileMetadata.restoredMode(sourceMode: 0o044, sourceKeepsPermissions: true), 0o644,
                       "The restore must still be able to read back and rename its own copy")
        XCTAssertEqual(GuardianFileMetadata.restoredMode(sourceMode: 0o100644, sourceKeepsPermissions: true), 0o644)
        XCTAssertEqual(GuardianFileMetadata.restoredMode(sourceMode: 0o6777, sourceKeepsPermissions: true), 0o755)
        XCTAssertNil(GuardianFileMetadata.restoredMode(sourceMode: 0o777, sourceKeepsPermissions: false),
                     "exFAT or FAT reports 0o777 for everything; keep the default 0o600")
        XCTAssertFalse(GuardianFileMetadata.fileSystemKeepsPermissions("exfat"))
        XCTAssertFalse(GuardianFileMetadata.fileSystemKeepsPermissions("msdos"))
        XCTAssertTrue(GuardianFileMetadata.fileSystemKeepsPermissions("apfs"))
    }

    func testRestoreToleratesMetadataTheLibraryVolumeCannotStoreButMirrorDoesNot() {
        for code in [ENOTSUP, EOPNOTSUPP, EPERM, EACCES, EINVAL] {
            XCTAssertTrue(GuardianFileMetadata.tolerates(code, into: .library), "errno \(code)")
            XCTAssertFalse(GuardianFileMetadata.tolerates(code, into: .mirror), "errno \(code)")
        }
        XCTAssertFalse(GuardianFileMetadata.tolerates(EIO, into: .library))
        XCTAssertFalse(GuardianFileMetadata.tolerates(ENOSPC, into: .library))
    }
}
