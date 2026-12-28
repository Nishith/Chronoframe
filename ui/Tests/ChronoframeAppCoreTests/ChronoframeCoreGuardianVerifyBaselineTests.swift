import Darwin
import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreGuardianVerifyBaselineTests: XCTestCase {
    private var temporaryDirectoryURL: URL!
    private var libraryRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeCoreGuardianVerifyBaselineTests-\(UUID().uuidString)", isDirectory: true)
        libraryRoot = temporaryDirectoryURL.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        #if DEBUG
        GuardianVerifyCapability.isEnabledOverride = nil
        #endif
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        libraryRoot = nil
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private let referenceDate = Date(timeIntervalSince1970: 1_600_000_000)

    private func entry(
        _ path: String,
        trustState: GuardianTrustState,
        digest: String = "d1",
        size: Int64 = 10
    ) -> GuardianManifestEntry {
        GuardianManifestEntry(
            relativePath: path,
            size: size,
            modificationTime: 100,
            digest: digest,
            trustState: trustState,
            provenance: trustState == .trusted ? .userAccepted : nil,
            firstObservedAt: referenceDate,
            lastVerifiedAt: trustState == .trusted ? referenceDate : nil
        )
    }

    private func newFinding(_ path: String, digest: String = "d1", size: Int64 = 10) -> GuardianIntegrityFinding {
        GuardianIntegrityFinding(
            relativePath: path,
            status: .new,
            trustState: .unprotected,
            observedIdentity: FileIdentity(size: size, digest: digest),
            observedModificationTime: 100
        )
    }

    private func report(
        _ findings: [GuardianIntegrityFinding],
        partial: Bool = false
    ) -> GuardianIntegrityReport {
        GuardianIntegrityReport(
            generatedAt: referenceDate,
            libraryRoot: libraryRoot.path,
            findings: findings,
            partialScan: partial
        )
    }

    private func writeReceipt(
        named name: String,
        status: String? = "COMPLETED",
        schemaVersion: Int? = 3,
        transfers: [(dest: String, hash: String)],
        in logsDirectory: URL? = nil
    ) throws {
        let logs = logsDirectory ?? libraryRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        var object: [String: Any] = [
            "transfers": transfers.map { ["source": "/src/x", "dest": $0.dest, "hash": $0.hash] },
        ]
        if let status { object["status"] = status }
        if let schemaVersion { object["schemaVersion"] = schemaVersion }
        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: logs.appendingPathComponent(name))
    }

    private func receipt(
        status: String? = "COMPLETED",
        transfers: [(dest: String, hash: String)]
    ) -> RevertReceipt {
        RevertReceipt(
            schemaVersion: 3,
            status: status,
            transfers: transfers.map { RevertReceiptTransfer(source: "/src/x", dest: $0.dest, hash: $0.hash) }
        )
    }

    private func snapshot(of root: URL) throws -> [String] {
        var lines: [String] = []
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey],
            options: []
        ))
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let relative = url.path.replacingOccurrences(of: root.path, with: "")
            let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? -1
            lines.append("\(relative)|\(values.fileSize ?? -1)|\(mtime)")
        }
        let rootValues = try root.resourceValues(forKeys: [.contentModificationDateKey])
        lines.append("<root>|\(rootValues.contentModificationDate?.timeIntervalSince1970 ?? -1)")
        return lines.sorted()
    }

    // MARK: - Capability and sidebar

    func testVerifyHiddenWhenCapabilityOff() throws {
        #if DEBUG
        GuardianVerifyCapability.isEnabledOverride = false
        XCTAssertFalse(GuardianVerifyCapability.isEnabled)
        XCTAssertFalse(SidebarDestination.primaryNavigationCases.contains(.verify))
        XCTAssertTrue(SidebarDestination.allCases.contains(.verify), "The case exists; only the sidebar entry is gated")
        #else
        throw XCTSkip("The override exists only in DEBUG builds")
        #endif
    }

    func testVerifyFollowsDeduplicateWhenEnabled() throws {
        #if DEBUG
        GuardianVerifyCapability.isEnabledOverride = true
        let cases = SidebarDestination.primaryNavigationCases
        let dedupe = try XCTUnwrap(cases.firstIndex(of: .deduplicate))
        let verify = try XCTUnwrap(cases.firstIndex(of: .verify))
        XCTAssertEqual(verify, dedupe + 1)
        XCTAssertEqual(Array(cases.prefix(4)), [.organize, .photos, .deduplicate, .verify])
        let destination = SidebarDestination.verify
        XCTAssertEqual(destination.rawValue, "verify")
        XCTAssertEqual(destination.title, "Verify")
        XCTAssertEqual(destination.subtitle, "Check your archive for changed or missing files")
        XCTAssertFalse(destination.systemImage.isEmpty)
        XCTAssertEqual(destination.section, .library)
        #else
        throw XCTSkip("The override exists only in DEBUG builds")
        #endif
    }

    func testGuardianStaysHiddenWhenVerifyEnabled() throws {
        #if DEBUG
        GuardianVerifyCapability.isEnabledOverride = true
        XCTAssertFalse(GuardianCapability.isEnabled)
        XCTAssertTrue(SidebarDestination.primaryNavigationCases.contains(.verify))
        XCTAssertFalse(SidebarDestination.primaryNavigationCases.contains(.guardian))
        #else
        throw XCTSkip("The override exists only in DEBUG builds")
        #endif
    }

    func testEnabledWithoutOverride() {
        #if DEBUG
        GuardianVerifyCapability.isEnabledOverride = nil
        #endif
        XCTAssertTrue(GuardianVerifyCapability.isEnabled)
        XCTAssertTrue(SidebarDestination.primaryNavigationCases.contains(.verify))
    }

    // MARK: - Baseline planner

    func testFreshFolderMakesEveryHashedFileEligible() {
        let plan = GuardianVerifyBaseline.plan(
            report: report([newFinding("a.jpg"), newFinding("sub/b.jpg", digest: "d2")]),
            manifest: [:]
        )
        XCTAssertTrue(plan.isComplete)
        XCTAssertEqual(plan.startTrackingPaths, ["a.jpg", "sub/b.jpg"])
        XCTAssertEqual(plan.alreadyTrustedCount, 0)
        XCTAssertEqual(plan.heldForReviewCount, 0)
        XCTAssertEqual(plan.couldNotReadCount, 0)
        XCTAssertFalse(plan.hasBaseline)

        // An unprotected entry (recorded by an earlier scan) stays eligible.
        let unprotected = GuardianVerifyBaseline.plan(
            report: report([newFinding("a.jpg")]),
            manifest: ["a.jpg": entry("a.jpg", trustState: .unprotected)]
        )
        XCTAssertEqual(unprotected.startTrackingPaths, ["a.jpg"])

        // A new finding without an observed identity is never eligible.
        let noIdentity = GuardianVerifyBaseline.plan(
            report: report([GuardianIntegrityFinding(relativePath: "c.jpg", status: .new, trustState: .unprotected)]),
            manifest: [:]
        )
        XCTAssertTrue(noIdentity.startTrackingPaths.isEmpty)
    }

    // AGENTS-INVARIANT: 33
    func testTrustedFileIsNeverEligible() {
        // Even a (contradictory) .new finding for a path whose entry is trusted is refused.
        let contradictory = GuardianVerifyBaseline.plan(
            report: report([newFinding("a.jpg", digest: "other")]),
            manifest: ["a.jpg": entry("a.jpg", trustState: .trusted)]
        )
        XCTAssertTrue(contradictory.startTrackingPaths.isEmpty)

        // A verified trusted file is counted, not eligible.
        let verified = GuardianVerifyBaseline.plan(
            report: report([
                GuardianIntegrityFinding(
                    relativePath: "a.jpg",
                    status: .verified,
                    trustState: .trusted,
                    expectedIdentity: FileIdentity(size: 10, digest: "d1"),
                    observedIdentity: FileIdentity(size: 10, digest: "d1")
                ),
                newFinding("b.jpg"),
            ]),
            manifest: ["a.jpg": entry("a.jpg", trustState: .trusted)]
        )
        XCTAssertEqual(verified.startTrackingPaths, ["b.jpg"])
        XCTAssertEqual(verified.alreadyTrustedCount, 1)
        XCTAssertTrue(verified.hasBaseline)

        // A changed trusted file is held for review and never eligible.
        let changed = GuardianVerifyBaseline.plan(
            report: report([
                GuardianIntegrityFinding(
                    relativePath: "a.jpg",
                    status: .corrupt,
                    trustState: .changedPendingReview,
                    expectedIdentity: FileIdentity(size: 10, digest: "d1"),
                    observedIdentity: FileIdentity(size: 10, digest: "rotten")
                ),
            ]),
            manifest: ["a.jpg": entry("a.jpg", trustState: .changedPendingReview)]
        )
        XCTAssertTrue(changed.startTrackingPaths.isEmpty)
        XCTAssertEqual(changed.heldForReviewCount, 1)
    }

    // AGENTS-INVARIANT: 33
    func testPendingReviewFileIsNeverEligibleEvenWhenBytesMatchAgain() {
        // Bytes match the baseline again: the classifier reads .verified but the
        // trust state stays changedPendingReview.
        let matchingAgain = GuardianIntegrityFinding(
            relativePath: "a.jpg",
            status: .verified,
            trustState: .changedPendingReview,
            expectedIdentity: FileIdentity(size: 10, digest: "d1"),
            observedIdentity: FileIdentity(size: 10, digest: "d1")
        )
        let plan = GuardianVerifyBaseline.plan(
            report: report([matchingAgain]),
            manifest: ["a.jpg": entry("a.jpg", trustState: .changedPendingReview)]
        )
        XCTAssertTrue(plan.startTrackingPaths.isEmpty)
        XCTAssertEqual(plan.heldForReviewCount, 1)
        XCTAssertEqual(plan.alreadyTrustedCount, 0)

        // A .new finding over a pending-review entry is refused too.
        let contradictory = GuardianVerifyBaseline.plan(
            report: report([newFinding("a.jpg")]),
            manifest: ["a.jpg": entry("a.jpg", trustState: .changedPendingReview)]
        )
        XCTAssertTrue(contradictory.startTrackingPaths.isEmpty)
    }

    func testRetiredFileThatReappearsIsEligible() {
        let plan = GuardianVerifyBaseline.plan(
            report: report([newFinding("a.jpg")]),
            manifest: ["a.jpg": entry("a.jpg", trustState: .retired)]
        )
        XCTAssertEqual(plan.startTrackingPaths, ["a.jpg"])
    }

    // AGENTS-INVARIANT: 33
    func testPartialScanMakesNothingEligible() {
        let plan = GuardianVerifyBaseline.plan(
            report: report([newFinding("a.jpg"), newFinding("b.jpg")], partial: true),
            manifest: [:]
        )
        XCTAssertFalse(plan.isComplete)
        XCTAssertTrue(plan.startTrackingPaths.isEmpty)
    }

    func testAmbiguousReadingsAreCountedNotEligible() {
        let findings = [
            GuardianIntegrityFinding(relativePath: "cloud.jpg", status: .dataless, trustState: .unprotected),
            GuardianIntegrityFinding(relativePath: "locked.jpg", status: .unreadable, trustState: .unprotected),
            GuardianIntegrityFinding(relativePath: "busy.jpg", status: .changedDuringScan, trustState: .unprotected),
            newFinding("fine.jpg"),
        ]
        let plan = GuardianVerifyBaseline.plan(report: report(findings), manifest: [:])
        XCTAssertEqual(plan.couldNotReadCount, 3)
        XCTAssertEqual(plan.startTrackingPaths, ["fine.jpg"])
    }

    // MARK: - Receipt mismatches (INV-33)

    // AGENTS-INVARIANT: 33
    func testReceiptMismatchPathsAreEligibleFilesThatDifferFromTheirReceipt() {
        let findings = [
            newFinding("match.jpg", digest: "same"),
            newFinding("decayed.jpg", digest: "now"),
            newFinding("noreceipt.jpg", digest: "x"),
            newFinding("ineligible.jpg", digest: "now"),
            GuardianIntegrityFinding(relativePath: "unread.jpg", status: .new, trustState: .unprotected),
        ]
        let provenance: [String: FileIdentity] = [
            "match.jpg": FileIdentity(size: 10, digest: "same"),
            "decayed.jpg": FileIdentity(size: 10, digest: "then"),
            "ineligible.jpg": FileIdentity(size: 10, digest: "then"),
            "unread.jpg": FileIdentity(size: 10, digest: "then"),
        ]
        let eligible: Set<String> = ["match.jpg", "decayed.jpg", "noreceipt.jpg", "unread.jpg"]

        let mismatched = GuardianVerifyBaseline.receiptMismatchPaths(
            eligible: eligible,
            provenance: provenance,
            report: report(findings)
        )

        XCTAssertEqual(mismatched, ["decayed.jpg"])
    }

    // AGENTS-INVARIANT: 33
    func testReceiptMismatchEntriesKeepTheReceiptAsBaselineAndHoldForReview() {
        let now = referenceDate.addingTimeInterval(1_000)
        let findings = [
            newFinding("decayed.jpg", digest: "now", size: 10),
            newFinding("decayed.jpg", digest: "now", size: 10),
            newFinding("edited.jpg", digest: "now", size: 12),
            newFinding("noreceipt.jpg", digest: "x"),
        ]
        let provenance: [String: FileIdentity] = [
            "decayed.jpg": FileIdentity(size: 10, digest: "then"),
            "edited.jpg": FileIdentity(size: 10, digest: "then"),
        ]
        let earlier = entry("edited.jpg", trustState: .unprotected, digest: "now", size: 12)

        let entries = GuardianVerifyBaseline.receiptMismatchEntries(
            paths: ["decayed.jpg", "edited.jpg", "noreceipt.jpg"],
            provenance: provenance,
            report: report(findings),
            manifest: ["edited.jpg": earlier],
            now: now
        )

        XCTAssertEqual(entries.map(\.relativePath), ["decayed.jpg", "edited.jpg"], "one entry per path, none without a receipt")
        for entry in entries {
            XCTAssertEqual(entry.digest, "then", "the receipt's digest is the baseline, never today's bytes")
            XCTAssertEqual(entry.size, 10)
            XCTAssertEqual(entry.trustState, .changedPendingReview)
            XCTAssertEqual(entry.provenance, .verifiedTransfer)
            XCTAssertNil(entry.lastVerifiedAt)
            XCTAssertEqual(entry.modificationTime, 100)
        }
        XCTAssertEqual(entries[0].firstObservedAt, now)
        XCTAssertEqual(entries[1].firstObservedAt, referenceDate, "an existing entry keeps its first-observed date")

        // The classifier then reports them as changed: possible damage for the same size,
        // an edit for a different size.
        let manifest = Dictionary(uniqueKeysWithValues: entries.map { ($0.relativePath, $0) })
        let classified = GuardianIntegrityClassifier().classify(
            libraryRoot: libraryRoot.path,
            manifest: manifest,
            observations: [
                GuardianFileObservation(relativePath: "decayed.jpg", size: 10, modificationTime: 100, digest: "now", outcome: .hashed),
                GuardianFileObservation(relativePath: "edited.jpg", size: 12, modificationTime: 100, digest: "now", outcome: .hashed),
            ],
            partialScan: false,
            now: now
        )
        let byPath = Dictionary(uniqueKeysWithValues: classified.findings.map { ($0.relativePath, $0) })
        XCTAssertEqual(byPath["decayed.jpg"]?.status, .corrupt)
        XCTAssertEqual(byPath["edited.jpg"]?.status, .modified)
        XCTAssertEqual(byPath["decayed.jpg"]?.trustState, .changedPendingReview)
        XCTAssertFalse(GuardianVerifyBaseline.plan(report: classified, manifest: manifest).startTrackingPaths.contains("decayed.jpg"))
    }

    // MARK: - Receipt provenance

    // AGENTS-INVARIANT: 33
    func testReceiptProvenanceUsesReceiptsThatListVerifiedTransfersOnly() {
        let root = libraryRoot.path
        let provenance = GuardianVerifyBaseline.resolveReceiptProvenance(
            receipts: [
                receipt(status: "COMPLETED", transfers: [("\(root)/2024/a.jpg", "10_aaa")]),
                // A stopped or crash-recovered run lists the transfers that finished.
                receipt(status: "ABORTED", transfers: [("\(root)/2024/b.jpg", "11_bbb")]),
                // The legacy shape has no status; Revert accepts it deliberately.
                receipt(status: nil, transfers: [("\(root)/2024/c.jpg", "12_ccc")]),
                receipt(status: "CANCELLED", transfers: [("\(root)/2024/d.jpg", "13_ddd")]),
                receipt(status: "PENDING", transfers: [("\(root)/2024/e.jpg", "14_eee")]),
            ],
            libraryRoot: libraryRoot,
            libraryPaths: []
        ).identities
        XCTAssertEqual(provenance, [
            "2024/a.jpg": FileIdentity(size: 10, digest: "aaa"),
            "2024/b.jpg": FileIdentity(size: 11, digest: "bbb"),
            "2024/c.jpg": FileIdentity(size: 12, digest: "ccc"),
        ])
    }

    func testReceiptProvenanceDropsDestOutsideRoot() {
        let root = libraryRoot.path
        let provenance = GuardianVerifyBaseline.resolveReceiptProvenance(
            receipts: [
                receipt(transfers: [
                    ("\(root)/in.jpg", "10_aaa"),
                    ("\(root)-sibling/out.jpg", "10_bbb"),
                    ("/elsewhere/out.jpg", "10_ccc"),
                    ("\(root)/../escape.jpg", "10_ddd"),
                    ("relative/path.jpg", "10_eee"),
                    ("\(root)", "10_fff"),
                ]),
            ],
            libraryRoot: libraryRoot,
            libraryPaths: []
        ).identities
        XCTAssertEqual(Set(provenance.keys), ["in.jpg"])
    }

    func testReceiptProvenanceDropsConflictingIdentities() {
        let root = libraryRoot.path
        let provenance = GuardianVerifyBaseline.resolveReceiptProvenance(
            receipts: [
                receipt(transfers: [
                    ("\(root)/agree.jpg", "10_aaa"),
                    ("\(root)/conflict.jpg", "10_aaa"),
                    ("\(root)/bad.jpg", "not-a-hash"),
                    ("\(root)/empty.jpg", "10_"),
                ]),
                receipt(transfers: [
                    ("\(root)/agree.jpg", "10_aaa"),
                    ("\(root)/conflict.jpg", "10_bbb"),
                ]),
                // A third receipt that agrees with one side must not revive a conflict.
                receipt(transfers: [("\(root)/conflict.jpg", "10_aaa")]),
            ],
            libraryRoot: libraryRoot,
            libraryPaths: []
        ).identities
        XCTAssertEqual(provenance, ["agree.jpg": FileIdentity(size: 10, digest: "aaa")])
    }

    // AGENTS-INVARIANT: 33
    func testReceiptProvenanceFollowsARenamedMovedOrRecasedRoot() {
        let library = URL(fileURLWithPath: "/Volumes/Photos 1/Archive", isDirectory: true)
        let known: Set<String> = ["2024/a.jpg", "2024/b.jpg", "2023/c.jpg"]
        for recorded in ["/Volumes/Photos/Archive", "/volumes/photos 1/archive", "/Users/me/Pictures/Archive", "/Archive"] {
            let resolved = GuardianVerifyBaseline.resolveReceiptProvenance(
                receipts: [receipt(transfers: [
                    ("\(recorded)/2024/a.jpg", "10_aaa"),
                    ("\(recorded)/2024/b.jpg", "11_bbb"),
                    ("\(recorded)/2023/c.jpg", "12_ccc"),
                ])],
                libraryRoot: library,
                libraryPaths: known
            )
            XCTAssertEqual(
                resolved.identities,
                [
                    "2024/a.jpg": FileIdentity(size: 10, digest: "aaa"),
                    "2024/b.jpg": FileIdentity(size: 11, digest: "bbb"),
                    "2023/c.jpg": FileIdentity(size: 12, digest: "ccc"),
                ],
                recorded
            )
            XCTAssertFalse(resolved.requiresRefusal, recorded)
        }
    }

    // AGENTS-INVARIANT: 33
    func testReceiptProvenanceRefusesWhenNoTransferCanBePlacedUnderTheRoot() {
        let library = URL(fileURLWithPath: "/Volumes/Photos 1", isDirectory: true)
        let resolved = GuardianVerifyBaseline.resolveReceiptProvenance(
            receipts: [receipt(transfers: [("/Volumes/Photos/2024/gone.jpg", "10_aaa")])],
            libraryRoot: library,
            libraryPaths: ["2024/a.jpg"]
        )
        XCTAssertTrue(resolved.identities.isEmpty)
        XCTAssertEqual(resolved.reason, .noTransferMapsUnderRoot)
        XCTAssertTrue(resolved.requiresRefusal)

        // No receipts, or receipts with nothing usable in them, are plainly "no provenance".
        for receipts in [[], [receipt(transfers: [])], [receipt(transfers: [("relative.jpg", "10_aaa"), ("/x/y.jpg", "bad")])]] {
            let none = GuardianVerifyBaseline.resolveReceiptProvenance(receipts: receipts, libraryRoot: library, libraryPaths: ["a.jpg"])
            XCTAssertFalse(none.requiresRefusal)
        }
    }

    // AGENTS-INVARIANT: 33
    func testReceiptProvenanceRefusesWhenTheRecordedRootIsAmbiguous() {
        let library = URL(fileURLWithPath: "/Volumes/Moved", isDirectory: true)
        // "x/a.jpg" under one root and "a.jpg" under another both exist in the folder.
        let resolved = GuardianVerifyBaseline.resolveReceiptProvenance(
            receipts: [receipt(transfers: [("/Old/x/a.jpg", "10_aaa")])],
            libraryRoot: library,
            libraryPaths: ["x/a.jpg", "a.jpg"]
        )
        XCTAssertTrue(resolved.identities.isEmpty)
        XCTAssertEqual(resolved.reason, .recordedRootIsAmbiguous)
        XCTAssertTrue(resolved.requiresRefusal)
    }

    func testReceiptProvenanceKeepsTheExactRootWhenItMatches() {
        let root = libraryRoot.path
        let resolved = GuardianVerifyBaseline.resolveReceiptProvenance(
            receipts: [receipt(transfers: [("\(root)/a.jpg", "10_aaa"), ("/other/b.jpg", "10_bbb")])],
            libraryRoot: libraryRoot,
            libraryPaths: ["b.jpg"]
        )
        XCTAssertEqual(resolved.identities, ["a.jpg": FileIdentity(size: 10, digest: "aaa")])
        XCTAssertFalse(resolved.requiresRefusal)
    }

    func testReceiptProvenanceKeysAreNFC() {
        let decomposed = "caf\u{0065}\u{0301}.jpg"
        let composed = "caf\u{00E9}.jpg"
        let provenance = GuardianVerifyBaseline.resolveReceiptProvenance(
            receipts: [receipt(transfers: [("\(libraryRoot.path)/\(decomposed)", "10_aaa")])],
            libraryRoot: libraryRoot,
            libraryPaths: []
        ).identities
        XCTAssertEqual(provenance.count, 1)
        let key = provenance.keys.first
        XCTAssertEqual(key?.unicodeScalars.map(\.value), composed.unicodeScalars.map(\.value))
        XCTAssertEqual(key, GuardianPathNormalization.canonicalKey(decomposed))
    }

    // MARK: - Receipt reader

    func testReaderSkipsDedupeAndReorganizeReceipts() throws {
        let root = libraryRoot.path
        try writeReceipt(named: "audit_receipt_20260101_000000.json", transfers: [("\(root)/a.jpg", "10_aaa")])
        try writeReceipt(named: "dedupe_audit_receipt_20260101_000000.json", transfers: [("\(root)/b.jpg", "10_bbb")])
        try writeReceipt(named: "reorganize_audit_receipt_20260101_000000.json", transfers: [("\(root)/c.jpg", "10_ccc")])
        try writeReceipt(named: "audit_receipt_20260101_000000.json.spool", transfers: [("\(root)/d.jpg", "10_ddd")])

        let result = GuardianVerifyReceiptReader().loadCompletedOrganizeReceipts(libraryRoot: libraryRoot)
        XCTAssertEqual(result.receipts.count, 1)
        XCTAssertEqual(result.receipts.first?.transfers.first?.dest, "\(root)/a.jpg")
        XCTAssertEqual(result.skippedCount, 0, "Other receipt kinds are not Organize receipts, so they are not counted as skipped")
    }

    // AGENTS-INVARIANT: 33
    func testReaderIgnoresRunOutcomeRecordsAndSpoolFiles() throws {
        let root = libraryRoot.path
        try Data("photo".utf8).write(to: libraryRoot.appendingPathComponent("a.jpg"))
        try writeReceipt(named: "audit_receipt_20260101_000000.json", transfers: [("\(root)/a.jpg", "5_aaa")])
        // Find-and-account Copy Summary records sit in the same folder. The body is a
        // valid completed receipt, so only the file name keeps it out of the result.
        try writeReceipt(named: "run_outcome_20260101_000000.json", transfers: [("\(root)/b.jpg", "10_bbb")])
        try writeReceipt(named: "audit_receipt_20260101_000000.json.spool", transfers: [("\(root)/c.jpg", "10_ccc")])
        try writeReceipt(named: "dedupe_audit_receipt_20260101_000000.json.spool", transfers: [("\(root)/d.jpg", "10_ddd")])
        let before = try snapshot(of: libraryRoot)
        let namesBefore = try FileManager.default.subpathsOfDirectory(atPath: libraryRoot.path).sorted()

        let result = GuardianVerifyReceiptReader().loadCompletedOrganizeReceipts(libraryRoot: libraryRoot)

        XCTAssertEqual(result.receipts.count, 1)
        XCTAssertEqual(result.receipts.first?.transfers.map(\.dest), ["\(root)/a.jpg"])
        XCTAssertEqual(result.skippedCount, 0, "Copy Summary records and journals are not receipts, so they are not counted as skipped")
        XCTAssertEqual(try snapshot(of: libraryRoot), before)
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: libraryRoot.path).sorted(), namesBefore)
    }

    func testReaderSkipsSymlinkedReceipt() throws {
        let root = libraryRoot.path
        let outside = temporaryDirectoryURL.appendingPathComponent("outside", isDirectory: true)
        try writeReceipt(named: "real.json", transfers: [("\(root)/x.jpg", "10_xxx")], in: outside)
        let logs = libraryRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: logs.appendingPathComponent("audit_receipt_link.json"),
            withDestinationURL: outside.appendingPathComponent("real.json")
        )
        try writeReceipt(named: "audit_receipt_ok.json", transfers: [("\(root)/ok.jpg", "10_ooo")])

        let result = GuardianVerifyReceiptReader().loadCompletedOrganizeReceipts(libraryRoot: libraryRoot)
        XCTAssertEqual(result.receipts.count, 1)
        XCTAssertEqual(result.receipts.first?.transfers.first?.dest, "\(root)/ok.jpg")
        XCTAssertEqual(result.skippedCount, 1)
    }

    func testReaderReadsAbortedAndStatuslessReceiptsAndSkipsTheRest() throws {
        let root = libraryRoot.path
        try writeReceipt(named: "audit_receipt_a.json", status: "COMPLETED", transfers: [("\(root)/a.jpg", "10_aaa")])
        try writeReceipt(named: "audit_receipt_b.json", status: "ABORTED", transfers: [("\(root)/b.jpg", "10_bbb")])
        try writeReceipt(named: "audit_receipt_c.json", status: nil, schemaVersion: nil, transfers: [("\(root)/c.jpg", "10_ccc")])
        try writeReceipt(named: "audit_receipt_d.json", status: "PENDING", transfers: [])
        try writeReceipt(named: "audit_receipt_e.json", status: "FAILED", transfers: [("\(root)/e.jpg", "10_eee")])

        let result = GuardianVerifyReceiptReader().loadCompletedOrganizeReceipts(libraryRoot: libraryRoot)
        XCTAssertEqual(result.receipts.compactMap { $0.transfers.first?.dest }, ["\(root)/a.jpg", "\(root)/b.jpg", "\(root)/c.jpg"])
        XCTAssertEqual(result.skippedCount, 2)
    }

    func testReaderSkipsNewerSchemaAndMalformed() throws {
        let root = libraryRoot.path
        try writeReceipt(named: "audit_receipt_a_ok.json", transfers: [("\(root)/ok.jpg", "10_ooo")])
        try writeReceipt(named: "audit_receipt_b_newer.json", schemaVersion: 4, transfers: [("\(root)/n.jpg", "10_nnn")])
        try writeReceipt(named: "audit_receipt_c_cancelled.json", status: "CANCELLED", transfers: [("\(root)/c.jpg", "10_ccc")])
        try writeReceipt(named: "audit_receipt_d_nostatus.json", status: nil, transfers: [("\(root)/s.jpg", "10_sss")])
        try writeReceipt(named: "audit_receipt_g_pending.json", status: "PENDING", transfers: [])
        let logs = libraryRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        try Data("{ not json".utf8).write(to: logs.appendingPathComponent("audit_receipt_e_malformed.json"))
        try FileManager.default.createDirectory(
            at: logs.appendingPathComponent("audit_receipt_f_directory.json", isDirectory: true),
            withIntermediateDirectories: true
        )

        let result = GuardianVerifyReceiptReader().loadCompletedOrganizeReceipts(libraryRoot: libraryRoot)
        // The status-less (legacy) receipt is read; the others are skipped.
        XCTAssertEqual(result.receipts.map { $0.transfers.first?.dest }, ["\(root)/ok.jpg", "\(root)/s.jpg"])
        XCTAssertEqual(result.skippedCount, 5)
    }

    // AGENTS-INVARIANT: 33
    func testReaderNeverWritesIntoLibrary() throws {
        let root = libraryRoot.path
        try Data("photo".utf8).write(to: libraryRoot.appendingPathComponent("a.jpg"))
        try writeReceipt(named: "audit_receipt_ok.json", transfers: [("\(root)/a.jpg", "5_aaa")])
        try writeReceipt(named: "audit_receipt_newer.json", schemaVersion: 9, transfers: [])
        let logs = libraryRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        try Data("{ not json".utf8).write(to: logs.appendingPathComponent("audit_receipt_bad.json"))
        // The directory mtimes must be settled before the snapshot.
        let before = try snapshot(of: libraryRoot)
        let namesBefore = try FileManager.default.subpathsOfDirectory(atPath: libraryRoot.path).sorted()

        let result = GuardianVerifyReceiptReader().loadCompletedOrganizeReceipts(libraryRoot: libraryRoot)
        XCTAssertEqual(result.receipts.count, 1)
        XCTAssertEqual(result.skippedCount, 2)

        XCTAssertEqual(try snapshot(of: libraryRoot), before)
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: libraryRoot.path).sorted(), namesBefore)
    }

    func testReaderMissingLogsFolderIsEmpty() {
        let result = GuardianVerifyReceiptReader().loadCompletedOrganizeReceipts(libraryRoot: libraryRoot)
        XCTAssertEqual(result.receipts, [])
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: libraryRoot.appendingPathComponent(".organize_logs").path))
    }

    // AGENTS-INVARIANT: 33
    func testReaderReportsSkippedWhenLibraryRootIsMissingOrUnsearchable() throws {
        // A moved or disconnected library root must not be read as "no Organize receipts".
        let missingRoot = temporaryDirectoryURL.appendingPathComponent("disconnected-library", isDirectory: true)
        let missingResult = GuardianVerifyReceiptReader().loadCompletedOrganizeReceipts(libraryRoot: missingRoot)
        XCTAssertEqual(missingResult.receipts, [])
        XCTAssertGreaterThan(missingResult.skippedCount, 0, "Missing library root must fail closed with skippedCount > 0")

        // When lstat(.organize_logs) fails with EACCES (e.g. unsearchable parent folder),
        // it must fail closed with skippedCount > 0 rather than pretending .organize_logs is absent.
        let lockedRoot = temporaryDirectoryURL.appendingPathComponent("locked-library", isDirectory: true)
        let logsDir = lockedRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        try writeReceipt(named: "audit_receipt_20260101_000000.json", transfers: [("\(lockedRoot.path)/a.jpg", "5_aaa")], in: logsDir)
        XCTAssertEqual(chmod(lockedRoot.path, 0o000), 0)
        defer { _ = chmod(lockedRoot.path, 0o755) }

        if geteuid() != 0 {
            let lockedResult = GuardianVerifyReceiptReader().loadCompletedOrganizeReceipts(libraryRoot: lockedRoot)
            XCTAssertEqual(lockedResult.receipts, [])
            XCTAssertGreaterThan(lockedResult.skippedCount, 0, "EACCES on .organize_logs must fail closed with skippedCount > 0")
        }
    }
}
