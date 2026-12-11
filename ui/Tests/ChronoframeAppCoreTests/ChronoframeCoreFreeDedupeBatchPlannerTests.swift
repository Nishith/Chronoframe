import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreFreeDedupeBatchPlannerTests: XCTestCase {

    // MARK: Nil cases

    func testNilWhenWholePlanFits() {
        var fixture = Fixture()
        fixture.addGroup("a", deletes: 2, lane: .lookAtEach)
        fixture.addGroup("b", deletes: 1, lane: .lookAtEach)
        let full = fixture.fullPlan()
        XCTAssertEqual(full.count, 3)

        XCTAssertNil(fixture.batch(limit: 3), "a limit equal to the whole plan needs no batch")
        XCTAssertNil(fixture.batch(limit: 100))
        XCTAssertNotNil(fixture.batch(limit: 2), "one file short of the whole plan must offer a batch")
    }

    func testNilWhenLimitIsZero() {
        var fixture = Fixture()
        fixture.addGroup("a", deletes: 2, lane: .identical)
        fixture.addGroup("b", deletes: 2, lane: .identical)
        XCTAssertGreaterThan(fixture.fullPlan().count, 0)

        XCTAssertNil(fixture.batch(limit: 0))
        XCTAssertNil(fixture.batch(limit: -5))
    }

    // MARK: Limit and ordering

    func testBatchNeverExceedsLimit() {
        var fixture = Fixture()
        fixture.addGroup("a", deletes: 2, lane: .identical)
        fixture.addGroup("b", deletes: 3, lane: .nearlyIdentical)
        fixture.addGroup("c", deletes: 1, lane: .lookAtEach)
        fixture.addGroup("d", deletes: 2, lane: .lookAtEach)
        let full = fixture.fullPlan()
        XCTAssertEqual(full.count, 8)

        for limit in 1..<full.count {
            if let batch = fixture.batch(limit: limit) {
                XCTAssertLessThanOrEqual(batch.plan.count, limit, "limit \(limit)")
                XCTAssertGreaterThan(batch.plan.count, 0, "limit \(limit)")
            }
        }
        // Limit 1 cannot take any group here: the smallest identical group has two files.
        XCTAssertNil(fixture.batch(limit: 1))
        XCTAssertEqual(fixture.batch(limit: 2)?.plan.count, 2)
        // Limit 7 takes a, b and c (6 files); d would make 8, so the walk stops there.
        XCTAssertEqual(fixture.batch(limit: 7)?.plan.count, 6)
    }

    func testIdenticalGroupsAreTakenFirst() throws {
        var fixture = Fixture()
        let lookAtEach = fixture.addGroup("look", deletes: 2, lane: .lookAtEach)
        let nearly = fixture.addGroup("nearly", deletes: 2, lane: .nearlyIdentical)
        let identical = fixture.addGroup("same", deletes: 2, lane: .identical)
        XCTAssertEqual(DeduplicateReviewLane.lane(for: identical, snapshot: fixture.snapshot), .identical)
        XCTAssertEqual(DeduplicateReviewLane.lane(for: nearly, snapshot: fixture.snapshot), .nearlyIdentical)
        XCTAssertEqual(DeduplicateReviewLane.lane(for: lookAtEach, snapshot: fixture.snapshot), .lookAtEach)
        XCTAssertEqual(fixture.fullPlan().count, 6)

        let first = try XCTUnwrap(fixture.batch(limit: 2))
        XCTAssertEqual(first.includedClusterIDs, [identical.id])
        XCTAssertEqual(Set(first.plan.items.map(\.path)), identical.deletePaths)

        let second = try XCTUnwrap(fixture.batch(limit: 4))
        XCTAssertEqual(second.includedClusterIDs, [identical.id, nearly.id])
        XCTAssertEqual(second.plan.count, 4)

        // Limit 3 takes the identical group, then stops when the next group no longer fits.
        let third = try XCTUnwrap(fixture.batch(limit: 3))
        XCTAssertEqual(third.includedClusterIDs, [identical.id])
    }

    func testStopsAtFirstGroupThatDoesNotFit() throws {
        var fixture = Fixture()
        let small = fixture.addGroup("small", deletes: 1, lane: .lookAtEach)
        _ = fixture.addGroup("large", deletes: 3, lane: .lookAtEach)
        let later = fixture.addGroup("later", deletes: 1, lane: .lookAtEach)
        XCTAssertEqual(fixture.fullPlan().count, 5)

        let batch = try XCTUnwrap(fixture.batch(limit: 3))
        XCTAssertEqual(batch.includedClusterIDs, [small.id])
        XCTAssertEqual(batch.plan.count, 1)
        XCTAssertTrue(batch.plan.items.allSatisfy { !later.deletePaths.contains($0.path) },
                      "a later group that would fit is not taken once the walk has stopped")
    }

    // MARK: Safety

    // AGENTS-INVARIANT: 17
    func testBatchPlanIsSubsetOfFullPlanWithSameIdentities() throws {
        var fixture = Fixture()
        fixture.addGroup("a", deletes: 2, lane: .identical)
        fixture.addGroup("b", deletes: 2, lane: .nearlyIdentical)
        fixture.addGroup("c", deletes: 2, lane: .lookAtEach) { members in
            // The kept still owns a movie of its own, so the dropped still's movie is a duplicate.
            members[0].pairedPath = "/fx/c/keep.mov"
            members[0].isLivePhotoStill = true
            members[1].pairedPath = "/fx/c/d1.mov"
            members[1].isLivePhotoStill = true
        }
        let full = fixture.fullPlan()
        let fullByPath = Dictionary(uniqueKeysWithValues: full.items.map { ($0.path, $0) })
        XCTAssertEqual(full.count, 7, "six direct deletions plus the Live Photo partner")

        for limit in 1..<full.count {
            guard let batch = fixture.batch(limit: limit) else { continue }
            for item in batch.plan.items {
                let fullItem = try XCTUnwrap(fullByPath[item.path], "limit \(limit): \(item.path) is not in the full plan")
                XCTAssertEqual(item.expectedIdentity, fullItem.expectedIdentity)
                XCTAssertEqual(item.expectedIdentity, fixture.snapshot.identitiesByPath[item.path])
            }
        }
    }

    // AGENTS-INVARIANT: 35
    func testFreeBatchNeverContainsAProtectedPath() throws {
        var fixture = Fixture()
        fixture.configuration.protectedFolders = ["/fx/Protected"]
        // A small identical group and a larger group, each with a protected copy marked Delete.
        fixture.addGroup("a", deletes: 2, lane: .identical) { members in
            members[1].path = "/fx/Protected/a/d1.jpg"
        }
        fixture.addGroup("big", deletes: 4, lane: .lookAtEach) { members in
            members[1].path = "/fx/Protected/big/d1.jpg"
        }
        let full = fixture.fullPlan()
        XCTAssertEqual(full.count, 4, "premise: the protected copies are already out of the full plan")
        XCTAssertFalse(full.items.contains { $0.path.hasPrefix("/fx/Protected/") })

        var offered = 0
        for limit in 1..<full.count {
            guard let batch = fixture.batch(limit: limit) else { continue }
            offered += 1
            XCTAssertFalse(
                batch.plan.items.contains { $0.path.hasPrefix("/fx/Protected/") },
                "limit \(limit): a batch never names a protected path"
            )
        }
        XCTAssertGreaterThan(offered, 0)
        XCTAssertEqual(fixture.batch(limit: 2)?.plan.items.map(\.path), ["/fx/a/d2.jpg"])
    }

    // AGENTS-INVARIANT: 14
    func testPairPartnerInLeftOutGroupKeepsBothHalves() throws {
        var fixture = Fixture()
        // Group C is identical-lane and fits the limit on its own.
        let c = fixture.addGroup("c", deletes: 1, lane: .identical)
        // a/d1 and b/d1 are a RAW+JPEG pair; both are marked Delete in the full review.
        let a = fixture.addGroup("a", deletes: 1, lane: .lookAtEach) { members in
            members[1].pairedPath = "/fx/b/d1.jpg"
        }
        let b = fixture.addGroup("b", deletes: 1, lane: .lookAtEach) { members in
            members[1].pairedPath = "/fx/a/d1.jpg"
        }
        let full = fixture.fullPlan()
        XCTAssertEqual(Set(full.items.map(\.path)), ["/fx/c/d1.jpg", "/fx/a/d1.jpg", "/fx/b/d1.jpg"])

        let batch = try XCTUnwrap(fixture.batch(limit: 1))
        XCTAssertEqual(batch.includedClusterIDs, [c.id])
        let paths = Set(batch.plan.items.map(\.path))
        XCTAssertEqual(paths, ["/fx/c/d1.jpg"])
        XCTAssertFalse(paths.contains("/fx/a/d1.jpg"), "a pair half whose partner's group is left out stays")
        XCTAssertFalse(paths.contains("/fx/b/d1.jpg"))
        XCTAssertFalse(batch.plan.items.contains { $0.owningClusterID == a.id || $0.owningClusterID == b.id })

        // With limit 2 the pair still never splits: group A alone would have to
        // drop its half because B is forced Keep, so the walk accepts it empty
        // and then B joins only when the whole unit fits.
        let wide = try XCTUnwrap(fixture.batch(limit: 2))
        let widePaths = Set(wide.plan.items.map(\.path))
        XCTAssertEqual(widePaths.contains("/fx/a/d1.jpg"), widePaths.contains("/fx/b/d1.jpg"))
    }

    // AGENTS-INVARIANT: 14
    func testSharedSidecarSurvivesWhenAnOwnerIsLeftOut() throws {
        var fixture = Fixture()
        fixture.addGroup("a", deletes: 1, lane: .lookAtEach) { members in
            members[1].sidecarPaths = ["/fx/shared.xmp"]
        }
        fixture.addGroup("b", deletes: 1, lane: .lookAtEach) { members in
            members[1].sidecarPaths = ["/fx/shared.xmp"]
        }
        fixture.sidecarOwners["/fx/shared.xmp"] = ["/fx/a/d1.jpg", "/fx/b/d1.jpg"]

        let full = fixture.fullPlan()
        XCTAssertEqual(
            Set(full.items.map(\.path)),
            ["/fx/a/d1.jpg", "/fx/b/d1.jpg", "/fx/shared.xmp"],
            "premise: when both owners go, the shared sidecar goes with them"
        )

        let batch = try XCTUnwrap(fixture.batch(limit: 1))
        XCTAssertEqual(batch.plan.items.map(\.path), ["/fx/a/d1.jpg"])
        XCTAssertFalse(batch.plan.items.contains { $0.path == "/fx/shared.xmp" },
                       "a sidecar is deleted only when every owner is deleted")
    }

    func testNoGroupIsEmptiedByTheBatch() throws {
        var fixture = Fixture()
        fixture.addGroup("a", deletes: 2, lane: .identical)
        // Every member explicitly Delete: the planner's rail skips this group.
        let allDelete = fixture.addGroup("allDelete", deletes: 2, lane: .lookAtEach)
        fixture.decisions.byPath[allDelete.members[0].path] = .delete
        fixture.addGroup("b", deletes: 2, lane: .nearlyIdentical)
        fixture.addGroup("c", deletes: 1, lane: .lookAtEach)

        let full = fixture.fullPlan()
        XCTAssertFalse(full.items.contains { allDelete.deletePaths.contains($0.path) },
                       "premise: the all-Delete group is skipped by the planner")

        for limit in 1..<full.count {
            guard let batch = fixture.batch(limit: limit) else { continue }
            let deleted = Set(batch.plan.items.map(\.path))
            for cluster in fixture.clusters {
                let members = Set(cluster.members.map(\.path))
                XCTAssertFalse(members.isSubset(of: deleted), "limit \(limit): group \(cluster.id) was emptied")
            }
        }
    }

    func testDeferredCountIsFullMinusBatch() throws {
        var fixture = Fixture()
        fixture.addGroup("a", deletes: 2, lane: .identical)
        fixture.addGroup("b", deletes: 3, lane: .nearlyIdentical)
        fixture.addGroup("c", deletes: 2, lane: .lookAtEach)
        let fullCount = fixture.fullPlan().count
        XCTAssertEqual(fullCount, 7)

        for limit in 2..<fullCount {
            guard let batch = fixture.batch(limit: limit) else { continue }
            XCTAssertEqual(batch.deferredFileCount, fullCount - batch.plan.count, "limit \(limit)")
            XCTAssertGreaterThan(batch.deferredFileCount, 0)
        }
        XCTAssertEqual(try XCTUnwrap(fixture.batch(limit: 5)).deferredFileCount, 2)
    }

    func testPairKeepOverridesArePreserved() throws {
        var fixture = Fixture()
        // a/d1 is a Live Photo still whose MOV is not in any cluster; the person kept the MOV.
        fixture.addGroup("a", deletes: 1, lane: .lookAtEach) { members in
            // The kept still owns a movie of its own, so the dropped still's movie is a duplicate.
            members[0].pairedPath = "/fx/a/keep.mov"
            members[0].isLivePhotoStill = true
            members[1].pairedPath = "/fx/a/d1.mov"
            members[1].isLivePhotoStill = true
        }
        fixture.addGroup("c", deletes: 2, lane: .lookAtEach)
        fixture.decisions.pairKeepOverrides = ["/fx/a/d1.mov"]

        // Premise: without the override the MOV would follow its still.
        var withoutOverride = fixture.decisions
        withoutOverride.pairKeepOverrides = []
        let unprotected = DeduplicationPlanner.plan(
            decisions: withoutOverride,
            clusters: fixture.clusters,
            configuration: fixture.configuration,
            snapshot: fixture.snapshot
        )
        XCTAssertTrue(unprotected.items.contains { $0.path == "/fx/a/d1.mov" })

        let full = fixture.fullPlan()
        XCTAssertEqual(Set(full.items.map(\.path)), ["/fx/a/d1.jpg", "/fx/c/d1.jpg", "/fx/c/d2.jpg"])

        let batch = try XCTUnwrap(fixture.batch(limit: 2))
        XCTAssertEqual(batch.plan.items.map(\.path), ["/fx/a/d1.jpg"])
        XCTAssertFalse(batch.plan.items.contains { $0.path == "/fx/a/d1.mov" })
    }

    // AGENTS-INVARIANT: 14
    func testBatchNeverFansOutIntoAnUnreviewedGroup() throws {
        var fixture = Fixture()
        // The reviewed group holds a/X.jpg (Keep) and b/X.jpg (Delete). Each JPEG pairs with a
        // DNG; the DNGs form a group nobody has reviewed, and b/X.dng is its suggested keeper.
        fixture.addGroup("r", deletes: 1, lane: .lookAtEach) { members in
            members[0].path = "/fx/a/X.jpg"
            members[0].pairedPath = "/fx/a/X.dng"
            members[1].path = "/fx/b/X.jpg"
            members[1].pairedPath = "/fx/b/X.dng"
        }
        fixture.addGroup("other", deletes: 2, lane: .lookAtEach)
        fixture.fanoutProtectedPaths = ["/fx/a/X.dng", "/fx/b/X.dng"]

        // INV-14: a DNG outside the passed groups is unique content, so even an unprotected
        // plan no longer carries it along with its JPEG.
        let unprotected = DeduplicationPlanner.plan(
            decisions: fixture.decisions,
            clusters: fixture.clusters,
            configuration: fixture.configuration,
            snapshot: fixture.snapshot
        )
        XCTAssertFalse(unprotected.items.contains { $0.path == "/fx/b/X.dng" })

        let full = fixture.fullPlan()
        XCTAssertEqual(Set(full.items.map(\.path)), ["/fx/b/X.jpg", "/fx/other/d1.jpg", "/fx/other/d2.jpg"])

        // Every batch item is in the full plan with the same identity, and none is the keeper.
        let batch = try XCTUnwrap(fixture.batch(limit: 2))
        XCTAssertEqual(batch.plan.items.map(\.path), ["/fx/b/X.jpg"])
        XCTAssertFalse(batch.plan.items.contains { $0.path == "/fx/b/X.dng" })
        let fullIdentities = Dictionary(uniqueKeysWithValues: full.items.map { ($0.path, $0.expectedIdentity) })
        for item in batch.plan.items {
            XCTAssertEqual(fullIdentities[item.path], item.expectedIdentity)
        }
    }

    func testForcedKeepThatWouldUnskipAGroupStopsTheWalk() {
        var fixture = Fixture()
        // Group Y: y1 and y2 are both Delete (the planner's rail skips Y), and y1 is
        // paired with z1. Group Z: z1 is Delete, z2 is Keep.
        fixture.addGroup("y", deletes: 1, lane: .lookAtEach) { members in
            members[0].path = "/fx/y/y1.jpg"
            members[1].path = "/fx/y/y2.jpg"
            members[0].pairedPath = "/fx/z/z1.jpg"
        }
        let z = fixture.addGroup("z", deletes: 1, lane: .lookAtEach) { members in
            members[0].path = "/fx/z/z2.jpg"
            members[1].path = "/fx/z/z1.jpg"
            members[1].pairedPath = "/fx/y/y1.jpg"
        }
        let w = fixture.addGroup("w", deletes: 1, lane: .lookAtEach)
        fixture.decisions.byPath = [
            "/fx/y/y1.jpg": .delete,
            "/fx/y/y2.jpg": .delete,
            "/fx/z/z1.jpg": .delete,
            "/fx/z/z2.jpg": .keep,
            "/fx/w/keep.jpg": .keep,
            "/fx/w/d1.jpg": .delete,
        ]
        // Y's members: members[0] and [1] are y1 and y2, both Delete.

        let full = fixture.fullPlan()
        XCTAssertEqual(Set(full.items.map(\.path)), ["/fx/z/z1.jpg", "/fx/w/d1.jpg"],
                       "premise: Y is skipped and stays whole (INV-32); z1 is deleted without fanning out to y1")

        // The candidate the walk builds first: Y selected, Z and W forced Keep.
        var yOnly = fixture.decisions
        for cluster in [z, w] {
            for member in cluster.members { yOnly.byPath[member.path] = .keep }
        }
        let rejected = DeduplicationPlanner.plan(
            decisions: yOnly,
            clusters: fixture.clusters,
            configuration: fixture.configuration,
            snapshot: fixture.snapshot
        )
        XCTAssertEqual(rejected.items.map(\.path), ["/fx/y/y2.jpg"],
                       "forcing Z to Keep flips y1 to Keep and un-skips Y, which deletes y2")
        XCTAssertFalse(full.items.contains { $0.path == "/fx/y/y2.jpg" })

        // Limit 2: the Y-only candidate fits the limit but is not in the full plan, so
        // the walk stops. It must not skip ahead to Y+Z = {z1}, which would fit.
        XCTAssertNil(fixture.batch(limit: 2))

        // Sanity: the walk without that trap would have been able to take Y+Z.
        var yAndZ = fixture.decisions
        for member in w.members { yAndZ.byPath[member.path] = .keep }
        let skipped = DeduplicationPlanner.plan(
            decisions: yAndZ,
            clusters: fixture.clusters,
            configuration: fixture.configuration,
            snapshot: fixture.snapshot
        )
        XCTAssertEqual(Set(skipped.items.map(\.path)), ["/fx/z/z1.jpg"])
    }

    // MARK: Search

    /// Limit 1 on the Y/Z/W review above: the walk used to stop at Y, whose candidate
    /// un-skips Y. The prefix search verifies Y+Z too, and that candidate passes both
    /// checks, so the free batch is Z's single file.
    func testPrefixSearchTakesALaterPrefixThatPassesBothChecks() throws {
        var fixture = Fixture()
        fixture.addGroup("y", deletes: 1, lane: .lookAtEach) { members in
            members[0].path = "/fx/y/y1.jpg"
            members[1].path = "/fx/y/y2.jpg"
            members[0].pairedPath = "/fx/z/z1.jpg"
        }
        let z = fixture.addGroup("z", deletes: 1, lane: .lookAtEach) { members in
            members[0].path = "/fx/z/z2.jpg"
            members[1].path = "/fx/z/z1.jpg"
            members[1].pairedPath = "/fx/y/y1.jpg"
        }
        fixture.addGroup("w", deletes: 1, lane: .lookAtEach)
        fixture.decisions.byPath = [
            "/fx/y/y1.jpg": .delete,
            "/fx/y/y2.jpg": .delete,
            "/fx/z/z1.jpg": .delete,
            "/fx/z/z2.jpg": .keep,
            "/fx/w/keep.jpg": .keep,
            "/fx/w/d1.jpg": .delete,
        ]
        XCTAssertEqual(fixture.fullPlan().count, 2)

        let batch = try XCTUnwrap(fixture.batch(limit: 1))
        XCTAssertEqual(batch.plan.items.map(\.path), ["/fx/z/z1.jpg"])
        XCTAssertEqual(batch.includedClusterIDs, [z.id])
        XCTAssertEqual(batch.deferredFileCount, 1)
    }

    /// The predicted prefix fails (it un-skips Y); the search falls back to a smaller
    /// prefix that passes, as the one-group-at-a-time walk did.
    func testFailedPredictionFallsBackToASmallerPassingPrefix() throws {
        var fixture = Fixture()
        let p = fixture.addGroup("p", deletes: 1, lane: .lookAtEach)
        fixture.addGroup("y", deletes: 1, lane: .lookAtEach) { members in
            members[0].path = "/fx/y/y1.jpg"
            members[1].path = "/fx/y/y2.jpg"
            members[0].pairedPath = "/fx/z/z1.jpg"
        }
        fixture.addGroup("w", deletes: 1, lane: .lookAtEach)
        fixture.addGroup("z", deletes: 1, lane: .lookAtEach) { members in
            members[0].path = "/fx/z/z2.jpg"
            members[1].path = "/fx/z/z1.jpg"
            members[1].pairedPath = "/fx/y/y1.jpg"
        }
        fixture.decisions.byPath = [
            "/fx/p/keep.jpg": .keep,
            "/fx/p/d1.jpg": .delete,
            "/fx/y/y1.jpg": .delete,
            "/fx/y/y2.jpg": .delete,
            "/fx/z/z1.jpg": .delete,
            "/fx/z/z2.jpg": .keep,
            "/fx/w/keep.jpg": .keep,
            "/fx/w/d1.jpg": .delete,
        ]
        XCTAssertEqual(Set(fixture.fullPlan().items.map(\.path)), ["/fx/p/d1.jpg", "/fx/z/z1.jpg", "/fx/w/d1.jpg"])

        let batch = try XCTUnwrap(fixture.batch(limit: 2))
        XCTAssertEqual(batch.plan.items.map(\.path), ["/fx/p/d1.jpg"])
        XCTAssertEqual(batch.includedClusterIDs, [p.id])
    }

    /// The offer is recomputed on the main actor whenever a decision changes, so the
    /// number of full planner runs must stay logarithmic in the reviewed group count,
    /// not one per group taken.
    func testTenThousandReviewedGroupsNeedOnlyAHandfulOfPlannerRuns() throws {
        var fixture = Fixture()
        let lanes = DeduplicateReviewLane.allCases
        for index in 0..<10_000 {
            fixture.addGroup("g\(index)", deletes: 1 + index % 3, lane: lanes[index % lanes.count])
        }
        let full = fixture.fullPlan()
        XCTAssertGreaterThan(full.count, 100)
        let fullIdentities = Dictionary(uniqueKeysWithValues: full.items.map { ($0.path, $0.expectedIdentity) })

        var runs = 0
        let batch = try XCTUnwrap(FreeDedupeBatchPlanner.batch(
            decisions: fixture.decisions,
            reviewedClusters: fixture.clusters,
            configuration: fixture.configuration,
            snapshot: fixture.snapshot,
            fanoutProtectedPaths: fixture.fanoutProtectedPaths,
            limit: 100,
            onPlannerRun: { runs += 1 }
        ))

        XCTAssertLessThanOrEqual(runs, 4, "the old walk ran the planner about 100 times")
        XCTAssertLessThanOrEqual(batch.plan.count, 100)
        XCTAssertGreaterThan(batch.plan.count, 90, "the prediction should fill the allowance")
        for item in batch.plan.items {
            XCTAssertEqual(fullIdentities[item.path], item.expectedIdentity)
        }
        XCTAssertEqual(batch.deferredFileCount, full.count - batch.plan.count)
    }

    // MARK: Property

    func testPropertyRandomReviewsNeverExceedLimitOrLeaveTheFullPlan() {
        var prng = FreeBatchPRNG(seed: 0xF4EE_BA7C_0DED_0001)
        let cases = 300
        var nonNil = 0
        var rejectedWalks = 0

        for iteration in 0..<cases {
            let fixture = randomFixture(prng: &prng)
            let full = fixture.fullPlan()
            let limit = prng.intInRange(0...(max(1, full.count) + 1))
            let batch = fixture.batch(limit: limit)

            if full.count <= limit || limit <= 0 {
                XCTAssertNil(batch, "iteration \(iteration): limit \(limit), full \(full.count)")
                continue
            }
            guard let batch else {
                rejectedWalks += 1
                continue
            }
            nonNil += 1

            XCTAssertLessThanOrEqual(batch.plan.count, limit, "iteration \(iteration)")
            XCTAssertGreaterThan(batch.plan.count, 0, "iteration \(iteration)")
            XCTAssertEqual(batch.deferredFileCount, full.count - batch.plan.count, "iteration \(iteration)")

            let fullByPath = Dictionary(uniqueKeysWithValues: full.items.map { ($0.path, $0) })
            for item in batch.plan.items {
                guard let fullItem = fullByPath[item.path] else {
                    XCTFail("iteration \(iteration): \(item.path) is in the batch but not in the full plan")
                    continue
                }
                XCTAssertEqual(item.expectedIdentity, fullItem.expectedIdentity, "iteration \(iteration)")
            }

            let deleted = Set(batch.plan.items.map(\.path))
            for cluster in fixture.clusters {
                let members = Set(cluster.members.map(\.path))
                XCTAssertFalse(
                    members.isSubset(of: deleted),
                    "iteration \(iteration): batch deleted every member of \(cluster.id)"
                )
            }

            let fullOwners = Set(batch.plan.items.map(\.owningClusterID))
            XCTAssertEqual(Set(batch.includedClusterIDs), fullOwners, "iteration \(iteration)")
        }

        // The generator must exercise both outcomes or the property proves nothing.
        XCTAssertGreaterThan(nonNil, 40, "too few cases produced a batch (\(nonNil) of \(cases))")
        XCTAssertGreaterThan(rejectedWalks, 0, "no case ended without a batch")
    }
}

// MARK: - Fixture

private struct Fixture {
    var clusters: [DuplicateCluster] = []
    var decisions = DedupeDecisions()
    var sidecarOwners: [String: Set<String>] = [:]
    /// Members of groups the person has not reviewed.
    var fanoutProtectedPaths: Set<String> = []
    var configuration = DeduplicateConfiguration(
        destinationPath: "/fx",
        timeWindowSeconds: 30,
        similarityThreshold: 0.9,
        dhashHammingThreshold: 5,
        treatRawJpegPairsAsUnit: true,
        treatLivePhotoPairsAsUnit: true
    )

    /// Adds a group of `deletes + 1` photos: `keep.jpg` is Keep, `d1.jpg`... are Delete.
    /// `customize` may adjust the members (pairs, sidecars) before the cluster is built.
    @discardableResult
    mutating func addGroup(
        _ prefix: String,
        deletes: Int,
        lane: DeduplicateReviewLane,
        customize: (inout [PhotoCandidate]) -> Void = { _ in }
    ) -> DuplicateCluster {
        var members = [PhotoCandidate(path: "/fx/\(prefix)/keep.jpg", size: 1_000, modificationTime: 0)]
        for index in 1...max(1, deletes) {
            members.append(PhotoCandidate(path: "/fx/\(prefix)/d\(index).jpg", size: 1_000, modificationTime: 0))
        }
        customize(&members)
        let cluster = Fixture.makeCluster(members: members, lane: lane)
        clusters.append(cluster)
        for (index, member) in members.enumerated() {
            decisions.byPath[member.path] = index == 0 ? .keep : .delete
        }
        return cluster
    }

    static func makeCluster(members: [PhotoCandidate], lane: DeduplicateReviewLane) -> DuplicateCluster {
        let kind: ClusterKind
        let confidence: ConfidenceLevel
        switch lane {
        case .identical: (kind, confidence) = (.exactDuplicate, .high)
        case .nearlyIdentical: (kind, confidence) = (.nearDuplicate, .high)
        case .lookAtEach: (kind, confidence) = (.nearDuplicate, .medium)
        }
        return DuplicateCluster(
            kind: kind,
            members: members,
            suggestedKeeperIDs: [members[0].id],
            bytesIfPruned: 0,
            annotation: ClusterAnnotation(confidence: confidence, matchReason: MatchReason(kind: kind))
        )
    }

    /// Every file the scan saw has an identity. Members of an exact cluster
    /// share one; everything else is unique by path.
    var snapshot: DeduplicateScanSnapshot {
        var identities: [String: FileIdentity] = [:]
        for cluster in clusters {
            for member in cluster.members {
                let digest = cluster.kind == .exactDuplicate ? "exact-\(cluster.id.uuidString)" : "path-\(member.path)"
                identities[member.path] = FileIdentity(size: member.size, digest: digest)
            }
        }
        for member in clusters.flatMap(\.members) {
            for extra in [member.pairedPath].compactMap({ $0 }) + member.sidecarPaths where identities[extra] == nil {
                identities[extra] = FileIdentity(size: 500, digest: "path-\(extra)")
            }
        }
        return DeduplicateScanSnapshot(identitiesByPath: identities, sidecarOwners: sidecarOwners)
    }

    func fullPlan() -> DeduplicationPlan {
        DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: clusters,
            configuration: configuration,
            snapshot: snapshot,
            fanoutProtectedPaths: fanoutProtectedPaths
        )
    }

    func batch(limit: Int) -> FreeDedupeBatch? {
        FreeDedupeBatchPlanner.batch(
            decisions: decisions,
            reviewedClusters: clusters,
            configuration: configuration,
            snapshot: snapshot,
            fanoutProtectedPaths: fanoutProtectedPaths,
            limit: limit
        )
    }
}

private extension DuplicateCluster {
    /// Paths of every member except the first (the Keep in `Fixture.addGroup`).
    var deletePaths: Set<String> { Set(members.dropFirst().map(\.path)) }
}

private func randomFixture(prng: inout FreeBatchPRNG) -> Fixture {
    var fixture = Fixture()
    fixture.configuration.treatRawJpegPairsAsUnit = prng.bool()
    fixture.configuration.treatLivePhotoPairsAsUnit = prng.bool()

    let clusterCount = prng.intInRange(2...6)
    var membersByCluster: [[PhotoCandidate]] = []
    var lanes: [DeduplicateReviewLane] = []
    for clusterIndex in 0..<clusterCount {
        let memberCount = prng.intInRange(2...4)
        let members = (0..<memberCount).map { memberIndex in
            PhotoCandidate(path: "/fx/c\(clusterIndex)/m\(memberIndex).jpg", size: 1_000, modificationTime: 0)
        }
        membersByCluster.append(members)
        lanes.append(DeduplicateReviewLane.allCases[prng.intInRange(0...2)])
    }

    // Cross-group pairs, so one group's Delete can be a partner of another group's file.
    var paired: Set<String> = []
    for _ in 0..<prng.intInRange(0...3) {
        let a = prng.intInRange(0...(clusterCount - 1))
        let b = prng.intInRange(0...(clusterCount - 1))
        guard a != b else { continue }
        let ai = prng.intInRange(0...(membersByCluster[a].count - 1))
        let bi = prng.intInRange(0...(membersByCluster[b].count - 1))
        let pathA = membersByCluster[a][ai].path
        let pathB = membersByCluster[b][bi].path
        guard !paired.contains(pathA), !paired.contains(pathB) else { continue }
        paired.insert(pathA)
        paired.insert(pathB)
        let live = prng.bool()
        membersByCluster[a][ai].pairedPath = pathB
        membersByCluster[b][bi].pairedPath = pathA
        membersByCluster[a][ai].isLivePhotoStill = live
        membersByCluster[b][bi].isLivePhotoStill = live
    }

    // Singleton partners that no cluster contains, some with a per-pair Keep override.
    for clusterIndex in 0..<clusterCount where prng.intInRange(0...3) == 0 {
        let memberIndex = prng.intInRange(0...(membersByCluster[clusterIndex].count - 1))
        guard !paired.contains(membersByCluster[clusterIndex][memberIndex].path) else { continue }
        let partner = "/fx/c\(clusterIndex)/m\(memberIndex).mov"
        membersByCluster[clusterIndex][memberIndex].pairedPath = partner
        membersByCluster[clusterIndex][memberIndex].isLivePhotoStill = true
        paired.insert(membersByCluster[clusterIndex][memberIndex].path)
        if prng.bool() { fixture.decisions.pairKeepOverrides.insert(partner) }
    }

    // A sidecar shared by two members of different groups.
    if clusterCount >= 2, prng.bool() {
        let a = prng.intInRange(0...(clusterCount - 1))
        var b = prng.intInRange(0...(clusterCount - 1))
        if a == b { b = (b + 1) % clusterCount }
        let ai = prng.intInRange(0...(membersByCluster[a].count - 1))
        let bi = prng.intInRange(0...(membersByCluster[b].count - 1))
        let sidecar = "/fx/shared\(a)_\(b).xmp"
        membersByCluster[a][ai].sidecarPaths = [sidecar]
        membersByCluster[b][bi].sidecarPaths = [sidecar]
        fixture.sidecarOwners[sidecar] = [membersByCluster[a][ai].path, membersByCluster[b][bi].path]
    }

    for clusterIndex in 0..<clusterCount {
        let cluster = Fixture.makeCluster(members: membersByCluster[clusterIndex], lane: lanes[clusterIndex])
        fixture.clusters.append(cluster)
        // Mostly explicit choices; the rest fall to the planner's own defaults.
        for member in cluster.members where prng.intInRange(0...4) != 0 {
            fixture.decisions.byPath[member.path] = prng.intInRange(0...2) == 0 ? .keep : .delete
        }
    }
    return fixture
}

private struct FreeBatchPRNG {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0xDEAD_BEEF_5A5A_C0DE : seed
    }

    mutating func next() -> UInt64 {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 0x2545_F491_4F6C_DD1D
    }

    mutating func intInRange(_ range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }

    mutating func bool() -> Bool {
        next() & 1 == 1
    }
}
