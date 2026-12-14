import Foundation
import XCTest
@testable import ChronoframeCore

/// Fixed regressions for the per-group safety rail: a group whose members
/// are all marked Delete is skipped, and nothing else in the plan may then
/// remove its members by another route.
final class DeduplicationPlannerGroupRailTests: XCTestCase {
    // AGENTS-INVARIANT: 32
    func testPairFanoutNeverEmptiesAGroupTheRailSkipped() {
        // The same RAW+JPEG folder imported twice, plus a third JPEG copy.
        let rawA = candidate("/lib/A/1.CR2", isRaw: true, pairedPath: "/lib/A/1.JPG")
        let rawB = candidate("/lib/B/1.CR2", isRaw: true, pairedPath: "/lib/B/1.JPG")
        let jpegA = candidate("/lib/A/1.JPG", pairedPath: "/lib/A/1.CR2")
        let jpegB = candidate("/lib/B/1.JPG", pairedPath: "/lib/B/1.CR2")
        let jpegC = candidate("/lib/C/1.JPG")
        let raws = cluster([rawA, rawB])
        let jpegs = cluster([jpegC, jpegA, jpegB])
        let decisions = DedupeDecisions(byPath: [
            rawA.path: .delete, rawB.path: .delete,
            jpegA.path: .delete, jpegB.path: .delete,
            jpegC.path: .keep,
        ])

        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [raws, jpegs],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [raws, jpegs])
        )

        let planned = Set(plan.items.map(\.path))
        XCTAssertEqual(planned, [jpegA.path, jpegB.path])
        XCTAssertFalse(planned.contains(rawA.path), "the skipped group must stay whole")
        XCTAssertFalse(planned.contains(rawB.path), "the skipped group must stay whole")
    }

    // AGENTS-INVARIANT: 32
    func testPairFanoutNeverEmptiesASkippedGroupWhateverTheGroupOrder() {
        let rawA = candidate("/lib/A/1.CR2", isRaw: true, pairedPath: "/lib/A/1.JPG")
        let rawB = candidate("/lib/B/1.CR2", isRaw: true, pairedPath: "/lib/B/1.JPG")
        let jpegA = candidate("/lib/A/1.JPG", pairedPath: "/lib/A/1.CR2")
        let jpegB = candidate("/lib/B/1.JPG", pairedPath: "/lib/B/1.CR2")
        let jpegC = candidate("/lib/C/1.JPG")
        let raws = cluster([rawA, rawB])
        let jpegs = cluster([jpegC, jpegA, jpegB])
        let decisions = DedupeDecisions(byPath: [
            rawA.path: .delete, rawB.path: .delete,
            jpegA.path: .delete, jpegB.path: .delete,
            jpegC.path: .keep,
        ])

        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [jpegs, raws],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [jpegs, raws])
        )

        XCTAssertEqual(Set(plan.items.map(\.path)), [jpegA.path, jpegB.path])
    }

    // AGENTS-INVARIANT: 32
    func testOverlappingGroupNeverEmptiesAGroupTheRailSkipped() {
        // Two identical copies form an exact group; the same two plus a
        // look-alike form a second group. Deleting both copies would empty
        // the exact group, so the rail skips it and the copies stay.
        let copyA = candidate("/lib/A/1.jpg")
        let copyB = candidate("/lib/B/1.jpg")
        let lookAlike = candidate("/lib/A/1b.jpg")
        let exact = cluster([copyA, copyB], kind: .exactDuplicate)
        let near = cluster([lookAlike, copyA, copyB], kind: .nearDuplicate)
        let decisions = DedupeDecisions(byPath: [
            copyA.path: .delete, copyB.path: .delete, lookAlike.path: .keep,
        ])

        for clusters in [[exact, near], [near, exact]] {
            let plan = DeduplicationPlanner.plan(
                decisions: decisions,
                clusters: clusters,
                configuration: configuration(),
                snapshot: testScanSnapshot(for: clusters)
            )
            XCTAssertEqual(plan.items.map(\.path), [], "both copies must survive")
        }
    }

    // AGENTS-INVARIANT: 6
    func testOverlappingExactAndNearClustersPreserveKeepRegardlessOfOrder() {
        // Exact cluster keeps copyA and deletes copyB; overlapping near cluster
        // suggests keeping lookAlike and deleting both copyA and copyB.
        // Keep must win for copyA in both cluster orders (CF-18).
        let copyA = candidate("/lib/A/1.jpg")
        let copyB = candidate("/lib/B/1.jpg")
        let lookAlike = candidate("/lib/A/1b.jpg")
        let exact = cluster([copyA, copyB], kind: .exactDuplicate)
        let highConfNear = cluster([lookAlike, copyA, copyB], kind: .nearDuplicate)

        for clusters in [[exact, highConfNear], [highConfNear, exact]] {
            let plan = DeduplicationPlanner.plan(
                decisions: DedupeDecisions(byPath: [:]),
                clusters: clusters,
                configuration: configuration(),
                snapshot: testScanSnapshot(for: clusters)
            )
            XCTAssertEqual(
                plan.items.map(\.path),
                [copyB.path],
                "copyA is the exact keeper and must not be overwritten to delete by a later near cluster"
            )

            let suggested = DeduplicationPlanner.suggestedDecisions(for: clusters, configuration: configuration())
            XCTAssertEqual(suggested.byPath[copyA.path], .keep)
            XCTAssertEqual(suggested.byPath[lookAlike.path], .keep)
            XCTAssertEqual(suggested.byPath[copyB.path], .delete)
        }

        // When the overlapping near cluster is review-only (medium confidence),
        // its default-Keep must not be order-dependently overwritten by the exact cluster.
        let reviewOnlyNear = DuplicateCluster(
            id: UUID(),
            kind: .nearDuplicate,
            members: [lookAlike, copyA, copyB],
            suggestedKeeperIDs: [lookAlike.id],
            bytesIfPruned: 0,
            annotation: ClusterAnnotation(confidence: .medium, matchReason: MatchReason(kind: .nearDuplicate), warnings: [])
        )
        for clusters in [[exact, reviewOnlyNear], [reviewOnlyNear, exact]] {
            let plan = DeduplicationPlanner.plan(
                decisions: DedupeDecisions(byPath: [:]),
                clusters: clusters,
                configuration: configuration(),
                snapshot: testScanSnapshot(for: clusters)
            )
            XCTAssertEqual(
                plan.items.map(\.path),
                [],
                "default-Keep in an overlapping review-only cluster must win regardless of cluster order"
            )

            // Positive: an explicit user Delete on copyB still deletes copyB in both orders
            // while keeping copyA and lookAlike.
            let explicitPlan = DeduplicationPlanner.plan(
                decisions: DedupeDecisions(byPath: [copyB.path: .delete]),
                clusters: clusters,
                configuration: configuration(),
                snapshot: testScanSnapshot(for: clusters)
            )
            XCTAssertEqual(explicitPlan.items.map(\.path), [copyB.path])
        }
    }

    func testAGroupWithAKeptMemberStillFansOutToItsPairPartner() {
        // The rail change must not stop ordinary pair fan-out.
        let rawA = candidate("/lib/A/1.CR2", isRaw: true, pairedPath: "/lib/A/1.JPG")
        let rawB = candidate("/lib/B/1.CR2", isRaw: true, pairedPath: "/lib/B/1.JPG")
        let jpegA = candidate("/lib/A/1.JPG", pairedPath: "/lib/A/1.CR2")
        let jpegB = candidate("/lib/B/1.JPG", pairedPath: "/lib/B/1.CR2")
        let raws = cluster([rawA, rawB])
        let jpegs = cluster([jpegA, jpegB])
        let decisions = DedupeDecisions(byPath: [
            rawA.path: .keep, rawB.path: .delete,
            jpegA.path: .keep, jpegB.path: .delete,
        ])

        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [raws, jpegs],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [raws, jpegs])
        )

        XCTAssertEqual(Set(plan.items.map(\.path)), [rawB.path, jpegB.path])
    }

    // MARK: Pair fan-out and groups nobody has reviewed

    // AGENTS-INVARIANT: 14
    func testPairFanoutNeverReachesAMemberOfAnUnreviewedGroup() {
        // Two folders each hold X.jpg and X.dng. The person approved the JPEG
        // group only; the DNG group has not been looked at and its suggested
        // keeper is b/X.dng.
        let jpegA = candidate("/lib/a/X.jpg", pairedPath: "/lib/a/X.dng")
        let jpegB = candidate("/lib/b/X.jpg", pairedPath: "/lib/b/X.dng")
        let dngA = candidate("/lib/a/X.dng", isRaw: true, pairedPath: "/lib/a/X.jpg")
        let dngB = candidate("/lib/b/X.dng", isRaw: true, pairedPath: "/lib/b/X.jpg")
        let reviewed = cluster([jpegA, jpegB])
        let unreviewed = cluster([dngB, dngA])
        let decisions = DedupeDecisions(byPath: [jpegA.path: .keep, jpegB.path: .delete])

        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [reviewed],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [reviewed]),
            fanoutProtectedPaths: Set(unreviewed.members.map(\.path))
        )

        XCTAssertEqual(plan.items.map(\.path), [jpegB.path], "b/X.dng is the unreviewed group's keeper and must stay")

        // INV-14: a DNG outside the passed groups is unique content, so even without the
        // protected set it no longer follows its pair partner into the plan.
        let unprotected = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [reviewed],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [reviewed])
        )
        XCTAssertEqual(Set(unprotected.items.map(\.path)), [jpegB.path])
    }

    // AGENTS-INVARIANT: 14
    func testLivePhotoFanoutNeverReachesAMemberOfAnUnreviewedGroup() {
        let stillA = candidate("/lib/a/IMG_1.HEIC", pairedPath: "/lib/a/IMG_1.MOV", isLivePhotoStill: true)
        let stillB = candidate("/lib/b/IMG_1.HEIC", pairedPath: "/lib/b/IMG_1.MOV", isLivePhotoStill: true)
        let movieA = candidate("/lib/a/IMG_1.MOV", pairedPath: "/lib/a/IMG_1.HEIC")
        let movieB = candidate("/lib/b/IMG_1.MOV", pairedPath: "/lib/b/IMG_1.HEIC")
        let reviewed = cluster([stillA, stillB])
        let unreviewed = cluster([movieB, movieA])
        let decisions = DedupeDecisions(byPath: [stillA.path: .keep, stillB.path: .delete])

        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [reviewed],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [reviewed]),
            fanoutProtectedPaths: Set(unreviewed.members.map(\.path))
        )

        XCTAssertEqual(plan.items.map(\.path), [stillB.path], "the unreviewed group's movie must stay")

        let unprotected = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [reviewed],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [reviewed])
        )
        XCTAssertEqual(Set(unprotected.items.map(\.path)), [stillB.path, movieB.path])
    }

    // AGENTS-INVARIANT: 14
    func testPairPartnerInNoGroupIsNeverFannedOut() {
        // A RAW in no group has no identical copy in the scan, so it stays (INV-14).
        let jpegA = candidate("/lib/a/X.jpg", pairedPath: "/lib/a/X.dng")
        let jpegB = candidate("/lib/b/X.jpg", pairedPath: "/lib/b/X.dng")
        let reviewed = cluster([jpegA, jpegB])
        let decisions = DedupeDecisions(byPath: [jpegA.path: .keep, jpegB.path: .delete])

        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [reviewed],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [reviewed]),
            fanoutProtectedPaths: ["/lib/c/unrelated.dng"]
        )

        XCTAssertEqual(Set(plan.items.map(\.path)), [jpegB.path])
    }

    // AGENTS-INVARIANT: 14
    func testReviewingBothGroupsKeepsKeepWinsForTheSamePair() {
        let jpegA = candidate("/lib/a/X.jpg", pairedPath: "/lib/a/X.dng")
        let jpegB = candidate("/lib/b/X.jpg", pairedPath: "/lib/b/X.dng")
        let dngA = candidate("/lib/a/X.dng", isRaw: true, pairedPath: "/lib/a/X.jpg")
        let dngB = candidate("/lib/b/X.dng", isRaw: true, pairedPath: "/lib/b/X.jpg")
        let jpegs = cluster([jpegA, jpegB])
        let dngs = cluster([dngB, dngA])
        let decisions = DedupeDecisions(byPath: [jpegA.path: .keep, jpegB.path: .delete])

        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [jpegs, dngs],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [jpegs, dngs])
        )

        // b/X.dng is kept by its own group, so Keep-wins keeps b/X.jpg; a/X.jpg's Keep keeps a/X.dng.
        XCTAssertEqual(plan.items.map(\.path), [])
    }

    // MARK: Helpers

    private func candidate(
        _ path: String,
        isRaw: Bool = false,
        pairedPath: String? = nil,
        isLivePhotoStill: Bool = false
    ) -> PhotoCandidate {
        PhotoCandidate(
            path: path,
            size: 1_000,
            modificationTime: 0,
            isRaw: isRaw,
            isLivePhotoStill: isLivePhotoStill,
            pairedPath: pairedPath
        )
    }

    private func cluster(_ members: [PhotoCandidate], kind: ClusterKind = .exactDuplicate) -> DuplicateCluster {
        DuplicateCluster(
            id: UUID(),
            kind: kind,
            members: members,
            suggestedKeeperIDs: [members[0].id],
            bytesIfPruned: 0,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: kind), warnings: [])
        )
    }

    private func configuration() -> DeduplicateConfiguration {
        DeduplicateConfiguration(
            destinationPath: "/tmp/destination",
            timeWindowSeconds: 30,
            similarityThreshold: 0.9,
            dhashHammingThreshold: 5,
            treatRawJpegPairsAsUnit: true,
            treatLivePhotoPairsAsUnit: true
        )
    }
}
