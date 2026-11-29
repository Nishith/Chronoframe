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

    // MARK: Helpers

    private func candidate(_ path: String, isRaw: Bool = false, pairedPath: String? = nil) -> PhotoCandidate {
        PhotoCandidate(path: path, size: 1_000, modificationTime: 0, isRaw: isRaw, pairedPath: pairedPath)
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
