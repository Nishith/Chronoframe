import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreDeduplicateReviewRestorerTests: XCTestCase {
    private let savedAt = Date(timeIntervalSince1970: 1_700_000_000)
    private let configuration = DeduplicateConfiguration(destinationPath: "/lib")

    private func identity(_ name: String) -> FileIdentity {
        FileIdentity(size: 100, digest: "digest-\(name)")
    }

    private func cluster(
        _ paths: [String], id: UUID = UUID(), confidence: ConfidenceLevel = .high
    ) -> DuplicateCluster {
        DuplicateCluster(
            id: id,
            kind: .exactDuplicate,
            members: paths.map { PhotoCandidate(path: $0, size: 100, modificationTime: 1) },
            suggestedKeeperIDs: [paths[0]],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: confidence, matchReason: MatchReason(kind: .exactDuplicate))
        )
    }

    private struct Fixture {
        var clusterA: DuplicateCluster
        var clusterB: DuplicateCluster
        var scan: DeduplicateScanSnapshot
        var suggested: DedupeDecisions
        var clusters: [DuplicateCluster] { [clusterA, clusterB] }
    }

    private func makeFixture() -> Fixture {
        let a = cluster(["/lib/a1.jpg", "/lib/a2.jpg"])
        let b = cluster(["/lib/b1.jpg", "/lib/b2.jpg"])
        var identities: [String: FileIdentity] = [:]
        for path in ["a1", "a2", "b1", "b2"] {
            identities["/lib/\(path).jpg"] = identity(path)
        }
        return Fixture(
            clusterA: a,
            clusterB: b,
            scan: DeduplicateScanSnapshot(identitiesByPath: identities),
            suggested: DedupeDecisions(byPath: [
                "/lib/a1.jpg": .keep, "/lib/a2.jpg": .delete,
                "/lib/b1.jpg": .keep, "/lib/b2.jpg": .delete,
            ])
        )
    }

    private func key(_ names: [String]) -> String {
        DeduplicateReviewKeys.groupKey(memberIdentities: names.map(identity))
    }

    private func snapshot(
        decisions: [DeduplicateSavedDecision] = [],
        approvals: [DeduplicateSavedGroupApproval] = [],
        focus: String? = nil,
        fingerprint: String? = nil
    ) -> DeduplicateReviewSnapshot {
        DeduplicateReviewSnapshot(
            folderPath: "/lib",
            savedAt: savedAt,
            configurationFingerprint: fingerprint ?? configuration.reviewFingerprint,
            decisions: decisions,
            approvals: approvals,
            focusGroupKey: focus
        )
    }

    private func restore(_ saved: DeduplicateReviewSnapshot, _ fixture: Fixture) -> DeduplicateReviewRestoration {
        DeduplicateReviewRestorer.restore(
            snapshot: saved,
            clusters: fixture.clusters,
            scanSnapshot: fixture.scan,
            suggested: fixture.suggested,
            currentFingerprint: configuration.reviewFingerprint
        )
    }

    // AGENTS-INVARIANT: 29
    func testRestoresDecisionOnlyWhenIdentityMatches() {
        let fixture = makeFixture()
        let saved = snapshot(decisions: [
            DeduplicateSavedDecision(path: "/lib/a2.jpg", identity: identity("a2"), decision: .keep),
            DeduplicateSavedDecision(path: "/lib/b2.jpg", identity: identity("b2-old"), decision: .keep),
        ])

        let result = restore(saved, fixture)

        XCTAssertEqual(result.decisions.byPath["/lib/a2.jpg"], .keep)
        XCTAssertEqual(result.decisions.byPath["/lib/b2.jpg"], .delete, "changed content must not carry a saved choice")
        XCTAssertEqual(result.restoredDecisionCount, 1)
        XCTAssertEqual(result.droppedDecisionCount, 1)
        XCTAssertEqual(result.savedAt, savedAt)
    }

    func testDroppedDecisionIsCountedAndSuggestionKept() {
        let fixture = makeFixture()
        let saved = snapshot(decisions: [
            // Path no longer in the scan.
            DeduplicateSavedDecision(path: "/lib/gone.jpg", identity: identity("gone"), decision: .delete),
            // Identity known to the scan but the path is not a cluster member.
            DeduplicateSavedDecision(path: "/lib/solo.jpg", identity: identity("solo"), decision: .delete),
            // Differing identity.
            DeduplicateSavedDecision(path: "/lib/a1.jpg", identity: identity("a1-old"), decision: .delete),
        ])
        var scan = fixture.scan
        var identities = scan.identitiesByPath
        identities["/lib/solo.jpg"] = identity("solo")
        scan = DeduplicateScanSnapshot(identitiesByPath: identities)
        var f = fixture
        f.scan = scan

        let result = restore(saved, f)

        XCTAssertEqual(result.decisions, fixture.suggested)
        XCTAssertNil(result.decisions.byPath["/lib/gone.jpg"])
        XCTAssertNil(result.decisions.byPath["/lib/solo.jpg"])
        XCTAssertEqual(result.restoredDecisionCount, 0)
        XCTAssertEqual(result.droppedDecisionCount, 3)
    }

    /// planning#103: one file of an exact pair is edited. The other did not change, it only
    /// stopped having a duplicate, and there is no group left to look at again.
    // AGENTS-INVARIANT: 29
    func testOneChangedFileInATwoFileGroupCountsOneChangeAndNoGroupToLookAt() {
        let fixture = makeFixture()
        let saved = snapshot(
            decisions: [
                DeduplicateSavedDecision(path: "/lib/a1.jpg", identity: identity("a1"), decision: .keep),
                DeduplicateSavedDecision(path: "/lib/a2.jpg", identity: identity("a2"), decision: .delete),
            ],
            approvals: [DeduplicateSavedGroupApproval(groupKey: key(["a1", "a2"]), memberCount: 2)]
        )

        let result = DeduplicateReviewRestorer.restore(
            snapshot: saved,
            clusters: [fixture.clusterB],
            scanSnapshot: DeduplicateScanSnapshot(
                identitiesByPath: ["/lib/b1.jpg": identity("b1"), "/lib/b2.jpg": identity("b2")],
                ungroupedIdentitiesByPath: ["/lib/a1.jpg": identity("a1-rotated"), "/lib/a2.jpg": identity("a2")]
            ),
            suggested: DedupeDecisions(byPath: ["/lib/b1.jpg": .keep, "/lib/b2.jpg": .delete]),
            currentFingerprint: configuration.reviewFingerprint
        )

        XCTAssertEqual(result.droppedDecisionCount, 2)
        XCTAssertEqual(result.unduplicatedDecisionCount, 1)
        XCTAssertEqual(result.changedGroupCount, 0, "the group is gone, so there is nothing to look at again")
        XCTAssertEqual(
            result.decisions.byPath, ["/lib/b1.jpg": .keep, "/lib/b2.jpg": .delete],
            "which choices are cleared does not change"
        )
        XCTAssertTrue(result.approvedClusterIDs.isEmpty)
    }

    /// The same through a real scan: the scan has to report identities for files in no group.
    // AGENTS-INVARIANT: 29
    func testRescanAfterEditingOneOfTwoCopiesReportsOneChangedFile() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReviewRestoreRescan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let names = ["A.jpg", "B.jpg", "C.jpg", "D.jpg"]
        for name in names {
            let contents = name < "C" ? "edited pair" : "untouched pair"
            try Data(contents.utf8).write(to: root.appendingPathComponent(name))
        }
        let scanner = DeduplicateScanner(imageAnalyzer: NoSimilarityImageAnalyzer())
        let configuration = DeduplicateConfiguration(destinationPath: root.path)
        func scan() async throws -> ([DuplicateCluster], DeduplicateScanSnapshot) {
            var clusters: [DuplicateCluster] = []
            var snapshot = DeduplicateScanSnapshot()
            for try await event in scanner.scan(configuration: configuration) {
                if case let .clusterDiscovered(cluster) = event { clusters.append(cluster) }
                if case let .complete(summary) = event { snapshot = summary.scanSnapshot }
            }
            return (clusters, snapshot)
        }

        let (before, beforeSnapshot) = try await scan()
        XCTAssertEqual(before.count, 2)
        let saved = DeduplicateReviewRestorer.capture(
            folderPath: root.path,
            savedAt: savedAt,
            configuration: configuration,
            decisions: DedupeDecisions(byPath: Dictionary(uniqueKeysWithValues: before.flatMap { cluster in
                cluster.members.map { ($0.path, DedupeDecision.keep) }
            })),
            approvedClusterIDs: Set(before.map(\.id)),
            clusters: before,
            scanSnapshot: beforeSnapshot,
            focusClusterID: nil
        )

        try Data("edited pair, rotated".utf8).write(to: root.appendingPathComponent("A.jpg"))
        let (after, afterSnapshot) = try await scan()
        XCTAssertEqual(after.count, 1)
        let result = DeduplicateReviewRestorer.restore(
            snapshot: saved,
            clusters: after,
            scanSnapshot: afterSnapshot,
            suggested: DedupeDecisions(),
            currentFingerprint: configuration.reviewFingerprint
        )

        XCTAssertEqual(result.restoredDecisionCount, 2)
        XCTAssertEqual(result.droppedDecisionCount, 2)
        XCTAssertEqual(result.unduplicatedDecisionCount, 1)
        XCTAssertEqual(result.changedGroupCount, 0)
    }

    func testApprovalRestoresWhenMemberIdentitiesUnchanged() {
        let fixture = makeFixture()
        let saved = snapshot(
            decisions: [
                DeduplicateSavedDecision(path: "/lib/a1.jpg", identity: identity("a1"), decision: .keep),
                DeduplicateSavedDecision(path: "/lib/a2.jpg", identity: identity("a2"), decision: .delete),
            ],
            approvals: [DeduplicateSavedGroupApproval(groupKey: key(["a1", "a2"]), memberCount: 2)]
        )

        let result = restore(saved, fixture)

        XCTAssertEqual(result.approvedClusterIDs, [fixture.clusterA.id])
        XCTAssertEqual(result.restoredGroupCount, 1)
        XCTAssertEqual(result.changedGroupCount, 0)
    }

    // AGENTS-INVARIANT: 29
    func testApprovalNotRestoredWhenAMemberChanged() {
        var fixture = makeFixture()
        let saved = snapshot(
            decisions: [DeduplicateSavedDecision(path: "/lib/a2.jpg", identity: identity("a2"), decision: .delete)],
            approvals: [DeduplicateSavedGroupApproval(groupKey: key(["a1", "a2"]), memberCount: 2)]
        )
        var identities = fixture.scan.identitiesByPath
        identities["/lib/a2.jpg"] = identity("a2-edited")
        fixture.scan = DeduplicateScanSnapshot(identitiesByPath: identities)
        fixture.suggested.byPath["/lib/a2.jpg"] = .keep

        let result = restore(saved, fixture)

        XCTAssertTrue(result.approvedClusterIDs.isEmpty)
        XCTAssertEqual(result.restoredGroupCount, 0)
        XCTAssertEqual(result.changedGroupCount, 1)
        XCTAssertEqual(result.decisions.byPath["/lib/a2.jpg"], .keep, "a stale Delete must not survive an edit")
        XCTAssertEqual(result.droppedDecisionCount, 1)
    }

    func testApprovalNotRestoredWhenMembershipGrew() {
        var fixture = makeFixture()
        let saved = snapshot(
            decisions: [
                DeduplicateSavedDecision(path: "/lib/a1.jpg", identity: identity("a1"), decision: .keep),
                DeduplicateSavedDecision(path: "/lib/a2.jpg", identity: identity("a2"), decision: .delete),
            ],
            approvals: [DeduplicateSavedGroupApproval(groupKey: key(["a1", "a2"]), memberCount: 2)]
        )
        fixture.clusterA = cluster(["/lib/a1.jpg", "/lib/a2.jpg", "/lib/a3.jpg"], id: fixture.clusterA.id)
        var identities = fixture.scan.identitiesByPath
        identities["/lib/a3.jpg"] = identity("a3")
        fixture.scan = DeduplicateScanSnapshot(identitiesByPath: identities)

        let result = restore(saved, fixture)

        XCTAssertTrue(result.approvedClusterIDs.isEmpty)
        XCTAssertEqual(result.restoredGroupCount, 0)
        XCTAssertEqual(result.changedGroupCount, 1)
    }

    func testGroupWithDroppedDecisionIsNotApproved() {
        let fixture = makeFixture()
        // Hand-built: the approval key matches current identities, but one of the
        // group's saved decisions carries a stale identity and is dropped.
        let saved = snapshot(
            decisions: [
                DeduplicateSavedDecision(path: "/lib/a2.jpg", identity: identity("a2-stale"), decision: .delete),
                DeduplicateSavedDecision(path: "/lib/b1.jpg", identity: identity("b1"), decision: .keep),
                DeduplicateSavedDecision(path: "/lib/b2.jpg", identity: identity("b2"), decision: .keep),
            ],
            approvals: [
                DeduplicateSavedGroupApproval(groupKey: key(["a1", "a2"]), memberCount: 2),
                DeduplicateSavedGroupApproval(groupKey: key(["b1", "b2"]), memberCount: 2),
            ]
        )

        let result = restore(saved, fixture)

        XCTAssertEqual(result.approvedClusterIDs, [fixture.clusterB.id])
        XCTAssertEqual(result.restoredGroupCount, 1)
        XCTAssertEqual(result.changedGroupCount, 1)
        XCTAssertEqual(result.restoredDecisionCount, 2)
        XCTAssertEqual(result.droppedDecisionCount, 1)
    }

    // AGENTS-INVARIANT: 29
    func testApprovalNotRestoredWhenAMemberPathChanged() {
        // Saved: delete A, keep B. Since then B was renamed to C (same content).
        let shared = identity("same-content")
        let other = identity("other-content")
        let a = cluster(["/lib/A.jpg", "/lib/C.jpg"])
        let scan = DeduplicateScanSnapshot(identitiesByPath: ["/lib/A.jpg": other, "/lib/C.jpg": shared])
        let key = DeduplicateReviewKeys.groupKey(memberIdentities: [other, shared])
        let saved = snapshot(
            decisions: [
                DeduplicateSavedDecision(path: "/lib/A.jpg", identity: other, decision: .delete),
                DeduplicateSavedDecision(path: "/lib/B.jpg", identity: shared, decision: .keep),
            ],
            approvals: [DeduplicateSavedGroupApproval(groupKey: key, memberCount: 2)]
        )

        let result = DeduplicateReviewRestorer.restore(
            snapshot: saved,
            clusters: [a],
            scanSnapshot: scan,
            suggested: DedupeDecisions(byPath: ["/lib/A.jpg": .keep, "/lib/C.jpg": .delete]),
            currentFingerprint: configuration.reviewFingerprint
        )

        XCTAssertTrue(result.approvedClusterIDs.isEmpty, "choices the user never made must not be approved")
        XCTAssertEqual(result.decisions.byPath["/lib/A.jpg"], .delete)
        XCTAssertEqual(result.decisions.byPath["/lib/C.jpg"], .delete)
        XCTAssertEqual(result.restoredGroupCount, 0)
        XCTAssertEqual(result.changedGroupCount, 1)
    }

    func testApprovalNotRestoredForSecondClusterSharingIdentities() {
        let shared1 = identity("s1")
        let shared2 = identity("s2")
        let first = cluster(["/lib/x1.jpg", "/lib/x2.jpg"])
        let second = cluster(["/lib/y1.jpg", "/lib/y2.jpg"])
        let scan = DeduplicateScanSnapshot(identitiesByPath: [
            "/lib/x1.jpg": shared1, "/lib/x2.jpg": shared2,
            "/lib/y1.jpg": shared1, "/lib/y2.jpg": shared2,
        ])
        let saved = snapshot(
            decisions: [
                DeduplicateSavedDecision(path: "/lib/x1.jpg", identity: shared1, decision: .keep),
                DeduplicateSavedDecision(path: "/lib/x2.jpg", identity: shared2, decision: .delete),
            ],
            approvals: [DeduplicateSavedGroupApproval(
                groupKey: DeduplicateReviewKeys.groupKey(memberIdentities: [shared1, shared2]),
                memberCount: 2
            )]
        )

        let result = DeduplicateReviewRestorer.restore(
            snapshot: saved,
            clusters: [first, second],
            scanSnapshot: scan,
            suggested: DedupeDecisions(byPath: [
                "/lib/x1.jpg": .keep, "/lib/x2.jpg": .delete,
                "/lib/y1.jpg": .keep, "/lib/y2.jpg": .delete,
            ]),
            currentFingerprint: configuration.reviewFingerprint
        )

        XCTAssertEqual(result.approvedClusterIDs, [first.id])
        XCTAssertEqual(result.restoredGroupCount, 1)
        XCTAssertEqual(result.changedGroupCount, 0)
    }

    func testApprovalNotRestoredWhenAMemberHasNoSavedDecision() {
        let fixture = makeFixture()
        let saved = snapshot(
            decisions: [DeduplicateSavedDecision(path: "/lib/a1.jpg", identity: identity("a1"), decision: .keep)],
            approvals: [DeduplicateSavedGroupApproval(groupKey: key(["a1", "a2"]), memberCount: 2)]
        )

        let result = restore(saved, fixture)

        XCTAssertTrue(result.approvedClusterIDs.isEmpty)
        XCTAssertEqual(result.restoredGroupCount, 0)
        XCTAssertEqual(result.changedGroupCount, 1)
    }

    func testFocusMapsToMatchingCluster() {
        let fixture = makeFixture()

        let matched = restore(snapshot(focus: key(["b1", "b2"])), fixture)
        XCTAssertEqual(matched.focusClusterID, fixture.clusterB.id)

        let unmatched = restore(snapshot(focus: key(["z1", "z2"])), fixture)
        XCTAssertNil(unmatched.focusClusterID)

        let none = restore(snapshot(focus: nil), fixture)
        XCTAssertNil(none.focusClusterID)
    }

    func testSettingsChangedFlag() {
        let fixture = makeFixture()
        let same = restore(snapshot(), fixture)
        XCTAssertFalse(same.settingsChanged)

        let differs = restore(snapshot(fingerprint: "another-fingerprint"), fixture)
        XCTAssertTrue(differs.settingsChanged)
    }

    func testCaptureOmitsDecisionsWithoutIdentity() {
        let fixture = makeFixture()
        var decisions = fixture.suggested
        decisions.byPath["/lib/unknown.jpg"] = .delete

        let captured = DeduplicateReviewRestorer.capture(
            folderPath: "/lib",
            savedAt: savedAt,
            configuration: configuration,
            decisions: decisions,
            approvedClusterIDs: [],
            clusters: fixture.clusters,
            scanSnapshot: fixture.scan,
            focusClusterID: nil
        )

        XCTAssertEqual(captured.decisions.count, 4)
        XCTAssertFalse(captured.decisions.contains { $0.path == "/lib/unknown.jpg" })
        XCTAssertEqual(captured.folderPath, "/lib")
        XCTAssertEqual(captured.savedAt, savedAt)
        XCTAssertEqual(captured.configurationFingerprint, configuration.reviewFingerprint)
        XCTAssertEqual(captured.version, DeduplicateReviewSnapshot.version)
    }

    func testCaptureThenRestoreIsIdentityOnUnchangedScan() {
        let fixture = makeFixture()
        var live = fixture.suggested
        live.byPath["/lib/a2.jpg"] = .keep
        let captured = DeduplicateReviewRestorer.capture(
            folderPath: "/lib",
            savedAt: savedAt,
            configuration: configuration,
            decisions: live,
            approvedClusterIDs: [fixture.clusterA.id],
            clusters: fixture.clusters,
            scanSnapshot: fixture.scan,
            focusClusterID: fixture.clusterA.id
        )
        XCTAssertEqual(captured.approvals, [DeduplicateSavedGroupApproval(groupKey: key(["a1", "a2"]), memberCount: 2)])
        XCTAssertEqual(captured.focusGroupKey, key(["a1", "a2"]))

        // A fresh scan of unchanged content: same members, new cluster UUIDs.
        let rescanA = cluster(["/lib/a1.jpg", "/lib/a2.jpg"])
        let rescanB = cluster(["/lib/b1.jpg", "/lib/b2.jpg"])
        let result = DeduplicateReviewRestorer.restore(
            snapshot: captured,
            clusters: [rescanA, rescanB],
            scanSnapshot: fixture.scan,
            suggested: fixture.suggested,
            currentFingerprint: configuration.reviewFingerprint
        )

        XCTAssertEqual(result.decisions, live)
        XCTAssertEqual(result.approvedClusterIDs, [rescanA.id])
        XCTAssertEqual(result.focusClusterID, rescanA.id)
        XCTAssertEqual(result.restoredDecisionCount, 2, "counts cover the reviewed group only (C-10)")
        XCTAssertEqual(result.droppedDecisionCount, 0)
        XCTAssertEqual(result.restoredGroupCount, 1)
        XCTAssertEqual(result.changedGroupCount, 0)
        XCTAssertFalse(result.settingsChanged)
    }

    // AGENTS-INVARIANT: 12
    func testRestoreNeverSetsHardDelete() {
        var fixture = makeFixture()
        fixture.suggested.hardDelete = true
        fixture.suggested.pairKeepOverrides = ["/lib/partner.mov"]
        let saved = snapshot(
            decisions: [DeduplicateSavedDecision(path: "/lib/a2.jpg", identity: identity("a2"), decision: .delete)]
        )

        let result = restore(saved, fixture)

        XCTAssertFalse(result.decisions.hardDelete)
        XCTAssertEqual(result.decisions.pairKeepOverrides, ["/lib/partner.mov"])
        XCTAssertFalse(String(decoding: (try? JSONEncoder().encode(saved)) ?? Data(), as: UTF8.self).contains("hardDelete"))
    }

    private func captureWithClusterAReviewed(_ fixture: Fixture) -> DeduplicateReviewSnapshot {
        DeduplicateReviewRestorer.capture(
            folderPath: "/lib",
            savedAt: savedAt,
            configuration: configuration,
            decisions: fixture.suggested,
            approvedClusterIDs: [fixture.clusterA.id],
            clusters: fixture.clusters,
            scanSnapshot: fixture.scan,
            focusClusterID: nil
        )
    }

    func testCaptureMarksOnlyDecisionsInReviewedGroups() {
        let fixture = makeFixture()

        let captured = captureWithClusterAReviewed(fixture)

        XCTAssertEqual(captured.decisions.count, 4, "every decision is still saved")
        let reviewedByPath = Dictionary(uniqueKeysWithValues: captured.decisions.map { ($0.path, $0.inReviewedGroup) })
        XCTAssertEqual(reviewedByPath, [
            "/lib/a1.jpg": true, "/lib/a2.jpg": true,
            "/lib/b1.jpg": false, "/lib/b2.jpg": false,
        ])
        XCTAssertEqual(captured.reviewedDecisionCount, 2)
    }

    func testCaptureOfAnUntouchedReviewIsEmpty() {
        let fixture = makeFixture()

        let untouched = DeduplicateReviewRestorer.capture(
            folderPath: "/lib", savedAt: savedAt, configuration: configuration,
            decisions: fixture.suggested, approvedClusterIDs: [],
            clusters: fixture.clusters, scanSnapshot: fixture.scan, focusClusterID: fixture.clusterA.id
        )

        XCTAssertEqual(untouched.decisions.count, 4, "every decision is still captured")
        XCTAssertTrue(untouched.isEmpty, "no approvals and no reviewed decisions: nothing to keep")
        XCTAssertFalse(captureWithClusterAReviewed(fixture).isEmpty)
    }

    private func unreviewed(_ name: String, _ decision: DedupeDecision) -> DeduplicateSavedDecision {
        DeduplicateSavedDecision(path: "/lib/\(name).jpg", identity: identity(name), decision: decision, inReviewedGroup: false)
    }

    /// A cluster that changed since the save must not inherit part of the old arrangement (D-DDP-124).
    func testUnreviewedDecisionIsNotRestoredIntoAChangedCluster() {
        let changed = cluster(["/lib/a1.jpg", "/lib/d.jpg"])
        let scan = DeduplicateScanSnapshot(identitiesByPath: [
            "/lib/a1.jpg": identity("a1"), "/lib/d.jpg": identity("d"),
        ])
        let suggested = DedupeDecisions(byPath: ["/lib/a1.jpg": .keep, "/lib/d.jpg": .delete])
        // Saved cluster was {a1: Delete, a2: Keep}; a2 is gone and d joined.
        let saved = snapshot(decisions: [unreviewed("a1", .delete), unreviewed("a2", .keep)])

        let result = DeduplicateReviewRestorer.restore(
            snapshot: saved, clusters: [changed], scanSnapshot: scan,
            suggested: suggested, currentFingerprint: configuration.reviewFingerprint
        )

        XCTAssertEqual(result.decisions.byPath, ["/lib/a1.jpg": .keep, "/lib/d.jpg": .delete],
                       "the changed cluster keeps its fresh suggestion and so still has a keeper")
    }

    func testUnreviewedDecisionsThatWouldLeaveNoKeeperAreNotRestored() {
        // Saved {a1: Delete, a2: Keep, a3: Delete}; the keeper left the cluster and {a1, a3} remains.
        let changed = cluster(["/lib/a1.jpg", "/lib/a3.jpg"])
        let scan = DeduplicateScanSnapshot(identitiesByPath: [
            "/lib/a1.jpg": identity("a1"), "/lib/a3.jpg": identity("a3"),
        ])
        let suggested = DedupeDecisions(byPath: ["/lib/a1.jpg": .keep, "/lib/a3.jpg": .delete])
        let saved = snapshot(decisions: [unreviewed("a1", .delete), unreviewed("a2", .keep), unreviewed("a3", .delete)])

        let result = DeduplicateReviewRestorer.restore(
            snapshot: saved, clusters: [changed], scanSnapshot: scan,
            suggested: suggested, currentFingerprint: configuration.reviewFingerprint
        )

        XCTAssertEqual(result.decisions.byPath, ["/lib/a1.jpg": .keep, "/lib/a3.jpg": .delete])
    }

    func testRestoredAndDroppedCountsIgnoreUnreviewedGroups() {
        var fixture = makeFixture()
        var saved = captureWithClusterAReviewed(fixture)
        // Change one file in each group since the save.
        var identities = fixture.scan.identitiesByPath
        identities["/lib/a2.jpg"] = identity("a2-edited")
        identities["/lib/b2.jpg"] = identity("b2-edited")
        fixture.scan = DeduplicateScanSnapshot(identitiesByPath: identities)
        saved = DeduplicateReviewSnapshot(
            folderPath: saved.folderPath, savedAt: saved.savedAt,
            configurationFingerprint: saved.configurationFingerprint,
            decisions: saved.decisions.map {
                DeduplicateSavedDecision(path: $0.path, identity: $0.identity, decision: .keep, inReviewedGroup: $0.inReviewedGroup)
            },
            approvals: saved.approvals, focusGroupKey: nil
        )

        let result = restore(saved, fixture)

        XCTAssertEqual(result.restoredDecisionCount, 1, "only a1 of the reviewed group")
        XCTAssertEqual(result.droppedDecisionCount, 1, "only a2 of the reviewed group")
        XCTAssertEqual(result.decisions.byPath["/lib/a1.jpg"], .keep)
        XCTAssertEqual(result.decisions.byPath["/lib/b1.jpg"], .keep)
        XCTAssertEqual(result.decisions.byPath["/lib/a2.jpg"], fixture.suggested.byPath["/lib/a2.jpg"])
        XCTAssertEqual(result.decisions.byPath["/lib/b2.jpg"], fixture.suggested.byPath["/lib/b2.jpg"])
    }

    func testUnreviewedDecisionsAreStillRestored() {
        let fixture = makeFixture()
        let saved = snapshot(decisions: [
            DeduplicateSavedDecision(path: "/lib/a1.jpg", identity: identity("a1"), decision: .delete, inReviewedGroup: false),
            DeduplicateSavedDecision(path: "/lib/a2.jpg", identity: identity("a2"), decision: .keep, inReviewedGroup: false),
            DeduplicateSavedDecision(path: "/lib/b1.jpg", identity: identity("b1"), decision: .delete, inReviewedGroup: false),
            DeduplicateSavedDecision(path: "/lib/b2.jpg", identity: identity("b2"), decision: .keep, inReviewedGroup: false),
        ])

        let result = restore(saved, fixture)

        XCTAssertEqual(result.decisions.byPath, [
            "/lib/a1.jpg": .delete, "/lib/a2.jpg": .keep,
            "/lib/b1.jpg": .delete, "/lib/b2.jpg": .keep,
        ])
        XCTAssertEqual(result.restoredDecisionCount, 0)
        XCTAssertEqual(result.droppedDecisionCount, 0)
        XCTAssertTrue(result.approvedClusterIDs.isEmpty)
    }

    /// A Delete nobody chose must not come back as a preselected one in a review-only group.
    // AGENTS-INVARIANT: 6
    func testUnreviewedDeleteNeverComesBackInAReviewOnlyGroup() {
        let weak = cluster(["/lib/a1.jpg", "/lib/a2.jpg"], confidence: .medium)
        let scan = DeduplicateScanSnapshot(identitiesByPath: [
            "/lib/a1.jpg": identity("a1"), "/lib/a2.jpg": identity("a2"),
        ])
        let start = DedupeDecisions(byPath: ["/lib/a1.jpg": .keep, "/lib/a2.jpg": .keep])
        func restore(_ decisions: [DeduplicateSavedDecision]) -> [String: DedupeDecision] {
            DeduplicateReviewRestorer.restore(
                snapshot: snapshot(decisions: decisions), clusters: [weak], scanSnapshot: scan,
                suggested: start, currentFingerprint: configuration.reviewFingerprint
            ).decisions.byPath
        }

        XCTAssertEqual(
            restore([unreviewed("a1", .keep), unreviewed("a2", .delete)]),
            ["/lib/a1.jpg": .keep, "/lib/a2.jpg": .keep]
        )

        let chosen = ["a1": DedupeDecision.keep, "a2": .delete].map {
            DeduplicateSavedDecision(path: "/lib/\($0.key).jpg", identity: identity($0.key), decision: $0.value, inReviewedGroup: true)
        }
        XCTAssertEqual(
            restore(chosen), ["/lib/a1.jpg": .keep, "/lib/a2.jpg": .delete],
            "a Delete from a reviewed group is the person's choice and still comes back"
        )
    }
}

private final class NoSimilarityImageAnalyzer: DedupeImageAnalyzing, @unchecked Sendable {
    func analyze(url: URL, size: Int64) -> DedupeImageAnalysis {
        DedupeImageAnalysis(
            captureDate: nil,
            pixelWidth: 32,
            pixelHeight: 32,
            dhash: nil,
            featurePrintData: nil,
            featurePrintFailureMessage: "fixture",
            quality: PhotoQualityScore(composite: 0.5, sharpness: 0.5, faceScore: nil)
        )
    }
}
