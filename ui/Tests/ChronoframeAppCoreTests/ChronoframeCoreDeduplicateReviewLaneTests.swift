import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreDeduplicateReviewLaneTests: XCTestCase {
    private let shared = FileIdentity(size: 4_000, digest: "shared-digest")

    func testIneligibleClusterIsLookAtEach() {
        // Medium confidence is never auto-eligible, even when the cluster is
        // exact and every identity matches.
        let cluster = makeCluster(kind: .exactDuplicate, confidence: .medium, paths: ["/a/1.jpg", "/a/2.jpg"])
        let snapshot = DeduplicateScanSnapshot(identitiesByPath: [
            "/a/1.jpg": shared,
            "/a/2.jpg": shared,
        ])
        XCTAssertFalse(DeduplicationPlanner.isAutomaticCommitEligible(cluster))
        XCTAssertEqual(DeduplicateReviewLane.lane(for: cluster, snapshot: snapshot), .lookAtEach)

        // A cluster with no annotation defaults to medium and is also ineligible.
        let unannotated = DuplicateCluster(
            kind: .exactDuplicate,
            members: [candidate("/b/1.jpg"), candidate("/b/2.jpg")],
            suggestedKeeperIDs: ["/b/1.jpg"],
            bytesIfPruned: 0
        )
        XCTAssertEqual(DeduplicateReviewLane.lane(for: unannotated, snapshot: snapshot), .lookAtEach)
    }

    // AGENTS-INVARIANT: 6
    func testExactClusterWithEqualIdentitiesIsIdentical() {
        let cluster = makeCluster(
            kind: .exactDuplicate,
            confidence: .high,
            paths: ["/a/1.jpg", "/a/2.jpg", "/a/3.jpg"]
        )
        let snapshot = DeduplicateScanSnapshot(identitiesByPath: [
            "/a/1.jpg": shared,
            "/a/2.jpg": shared,
            "/a/3.jpg": shared,
        ])
        XCTAssertTrue(DeduplicationPlanner.isAutomaticCommitEligible(cluster))
        XCTAssertEqual(DeduplicateReviewLane.lane(for: cluster, snapshot: snapshot), .identical)
    }

    func testExactClusterMissingAnIdentityFailsClosed() {
        let cluster = makeCluster(
            kind: .exactDuplicate,
            confidence: .high,
            paths: ["/a/1.jpg", "/a/2.jpg", "/a/3.jpg"]
        )
        let snapshot = DeduplicateScanSnapshot(identitiesByPath: [
            "/a/1.jpg": shared,
            "/a/2.jpg": shared,
        ])
        XCTAssertEqual(DeduplicateReviewLane.lane(for: cluster, snapshot: snapshot), .lookAtEach)

        let emptySnapshot = DeduplicateScanSnapshot()
        XCTAssertEqual(DeduplicateReviewLane.lane(for: cluster, snapshot: emptySnapshot), .lookAtEach)
    }

    func testExactClusterWithDifferingIdentitiesFailsClosed() {
        let cluster = makeCluster(kind: .exactDuplicate, confidence: .high, paths: ["/a/1.jpg", "/a/2.jpg"])
        let differentDigest = DeduplicateScanSnapshot(identitiesByPath: [
            "/a/1.jpg": shared,
            "/a/2.jpg": FileIdentity(size: 4_000, digest: "other-digest"),
        ])
        XCTAssertEqual(DeduplicateReviewLane.lane(for: cluster, snapshot: differentDigest), .lookAtEach)

        let differentSize = DeduplicateScanSnapshot(identitiesByPath: [
            "/a/1.jpg": shared,
            "/a/2.jpg": FileIdentity(size: 4_001, digest: "shared-digest"),
        ])
        XCTAssertEqual(DeduplicateReviewLane.lane(for: cluster, snapshot: differentSize), .lookAtEach)

        // An exact cluster with a single member never counts as identical.
        let single = makeCluster(kind: .exactDuplicate, confidence: .high, paths: ["/a/1.jpg"])
        let singleSnapshot = DeduplicateScanSnapshot(identitiesByPath: ["/a/1.jpg": shared])
        XCTAssertEqual(DeduplicateReviewLane.lane(for: single, snapshot: singleSnapshot), .lookAtEach)
    }

    func testHighConfidenceNearDuplicateIsNearlyIdentical() {
        // Equal identities do not matter for a non-exact cluster.
        let snapshot = DeduplicateScanSnapshot(identitiesByPath: [
            "/a/1.jpg": shared,
            "/a/2.jpg": shared,
        ])
        for kind in [ClusterKind.nearDuplicate, .burst] {
            let cluster = makeCluster(kind: kind, confidence: .high, paths: ["/a/1.jpg", "/a/2.jpg"])
            XCTAssertTrue(DeduplicationPlanner.isAutomaticCommitEligible(cluster))
            XCTAssertEqual(DeduplicateReviewLane.lane(for: cluster, snapshot: snapshot), .nearlyIdentical, "\(kind)")
        }
    }

    // AGENTS-INVARIANT: 6
    func testNonExactVideoClusterIsLookAtEach() {
        // A perceptual video cluster is never auto-eligible, even if an
        // annotation bug marked it high confidence.
        let cluster = makeCluster(
            kind: .nearDuplicate,
            confidence: .high,
            paths: ["/v/1.mov", "/v/2.mov"],
            mediaKind: .video
        )
        let snapshot = DeduplicateScanSnapshot(identitiesByPath: [
            "/v/1.mov": shared,
            "/v/2.mov": shared,
        ])
        XCTAssertFalse(DeduplicationPlanner.isAutomaticCommitEligible(cluster))
        XCTAssertEqual(DeduplicateReviewLane.lane(for: cluster, snapshot: snapshot), .lookAtEach)
    }

    // MARK: Fixtures

    private func candidate(_ path: String, mediaKind: MediaKind = .photo) -> PhotoCandidate {
        PhotoCandidate(path: path, size: 4_000, modificationTime: 0, mediaKind: mediaKind)
    }

    private func makeCluster(
        kind: ClusterKind,
        confidence: ConfidenceLevel,
        paths: [String],
        mediaKind: MediaKind = .photo
    ) -> DuplicateCluster {
        DuplicateCluster(
            kind: kind,
            members: paths.map { candidate($0, mediaKind: mediaKind) },
            suggestedKeeperIDs: [paths[0]],
            bytesIfPruned: 0,
            annotation: ClusterAnnotation(confidence: confidence, matchReason: MatchReason(kind: kind))
        )
    }
}
