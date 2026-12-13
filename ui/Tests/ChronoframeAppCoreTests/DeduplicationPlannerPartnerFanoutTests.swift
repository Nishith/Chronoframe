import Foundation
import XCTest
@testable import ChronoframeCore

/// INV-14 partner rule: the copy that has a RAW/MOV partner is the suggested
/// keeper, and a partner is trashed only when it is itself a duplicate. A RAW
/// outside every cluster has no identical copy in the scan (RAW files are
/// identity-hashed and exact-clustered), so fan-out never adds it. A Live
/// Photo MOV is never clustered, so a singleton MOV is added only when a
/// member the plan keeps owns a MOV of its own.
final class DeduplicationPlannerPartnerFanoutTests: XCTestCase {
    // MARK: Keeper suggestion

    // AGENTS-INVARIANT: 14
    func testPairedCopyOutranksLoneCopyWhenOtherwiseTied() throws {
        // The lone copy sorts first by path, so only the partner tie-break can pick the paired one.
        let lone = candidate("/lib/a/X.jpg")
        let paired = candidate("/lib/z/X.jpg", pairedPath: "/lib/z/X.dng")

        let clusters = DuplicateClusterer.exactDuplicateClusters(
            candidatesByIdentity: [FileIdentity(size: 1_000, digest: "same"): [lone, paired]]
        )
        let cluster = try XCTUnwrap(clusters.first)

        XCTAssertEqual(cluster.suggestedKeeperIDs, [paired.id])
    }

    // AGENTS-INVARIANT: 14
    func testPartnerTieBreakDoesNotOverrideQualityEvidence() {
        let sharper = candidate("/lib/a/X.jpg", qualityScore: 0.9)
        let paired = candidate("/lib/z/X.jpg", pairedPath: "/lib/z/X.dng", qualityScore: 0.5)

        let keepers = DuplicateClusterer.suggestKeeperIDs(for: [paired, sharper])

        XCTAssertEqual(keepers, [sharper.id])
    }

    // AGENTS-INVARIANT: 14
    func testAcceptingIdenticalCopiesTrashesOnlyTheLoneJpeg() throws {
        let lone = candidate("/lib/a/X.jpg")
        let paired = candidate("/lib/z/X.jpg", pairedPath: "/lib/z/X.dng")
        let cluster = try XCTUnwrap(DuplicateClusterer.exactDuplicateClusters(
            candidatesByIdentity: [FileIdentity(size: 1_000, digest: "same"): [lone, paired]]
        ).first)

        let decisions = DeduplicationPlanner.automaticDecisions(for: [cluster], configuration: configuration())
        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [cluster],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [cluster])
        )

        XCTAssertEqual(plan.items.map(\.path), [lone.path])
    }

    // MARK: RAW fan-out

    // AGENTS-INVARIANT: 14
    func testExplicitDeleteOnPairedJpegLeavesUniqueRawOutOfThePlan() {
        let paired = candidate("/lib/a/X.jpg", pairedPath: "/lib/a/X.dng")
        let lone = candidate("/lib/b/X.jpg")
        let cluster = exactCluster([paired, lone], keeper: lone)
        let decisions = DedupeDecisions(byPath: [paired.path: .delete, lone.path: .keep])

        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [cluster],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [cluster])
        )

        XCTAssertEqual(plan.items.map(\.path), [paired.path])
    }

    // AGENTS-INVARIANT: 14
    func testPartnerThatIsItselfADuplicateStillGoes() {
        let jpegA = candidate("/lib/a/X.jpg", pairedPath: "/lib/a/X.dng")
        let jpegB = candidate("/lib/b/X.jpg", pairedPath: "/lib/b/X.dng")
        let rawA = candidate("/lib/a/X.dng", isRaw: true, pairedPath: "/lib/a/X.jpg")
        let rawB = candidate("/lib/b/X.dng", isRaw: true, pairedPath: "/lib/b/X.jpg")
        let jpegs = exactCluster([jpegA, jpegB], keeper: jpegB)
        let raws = exactCluster([rawA, rawB], keeper: rawB)

        // Auto-selected: both high-confidence clusters mark the "a" copies Delete.
        let auto = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [:]),
            clusters: [jpegs, raws],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [jpegs, raws])
        )
        XCTAssertEqual(Set(auto.items.map(\.path)), [jpegA.path, rawA.path])

        // Explicit: the partner is marked Delete by the user.
        let explicit = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [
                jpegA.path: .delete, jpegB.path: .keep, rawA.path: .delete, rawB.path: .keep,
            ]),
            clusters: [jpegs, raws],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [jpegs, raws])
        )
        XCTAssertEqual(Set(explicit.items.map(\.path)), [jpegA.path, rawA.path])
    }

    // MARK: Live Photo fan-out (MOVs are never clustered)

    // AGENTS-INVARIANT: 14
    func testSingletonMovGoesWhenTheKeptStillHasItsOwnMov() {
        let kept = candidate("/lib/a/IMG_1.HEIC", pairedPath: "/lib/a/IMG_1.MOV", isLivePhotoStill: true)
        let dropped = candidate("/lib/b/IMG_1.HEIC", pairedPath: "/lib/b/IMG_1.MOV", isLivePhotoStill: true)
        let cluster = exactCluster([kept, dropped], keeper: kept)

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [:]),
            clusters: [cluster],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [cluster])
        )

        XCTAssertEqual(Set(plan.items.map(\.path)), [dropped.path, "/lib/b/IMG_1.MOV"])
        XCTAssertEqual(plan.items.first { $0.path == "/lib/b/IMG_1.MOV" }?.pairOrigin, .livePhoto)
    }

    // AGENTS-INVARIANT: 14
    func testSingletonMovStaysWhenTheKeptStillHasNoMov() {
        let kept = candidate("/lib/a/IMG_1.HEIC")
        let dropped = candidate("/lib/b/IMG_1.HEIC", pairedPath: "/lib/b/IMG_1.MOV", isLivePhotoStill: true)
        let cluster = exactCluster([kept, dropped], keeper: kept)

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [:]),
            clusters: [cluster],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [cluster])
        )

        XCTAssertEqual(plan.items.map(\.path), [dropped.path])
    }

    // AGENTS-INVARIANT: 14
    func testSingletonMovStaysWhenTheKeptMemberHasARawPartnerInstead() {
        // Same extension class: a kept RAW+JPEG partner does not justify trashing a MOV.
        let kept = candidate("/lib/a/IMG_1.HEIC", pairedPath: "/lib/a/IMG_1.DNG")
        let dropped = candidate("/lib/b/IMG_1.HEIC", pairedPath: "/lib/b/IMG_1.MOV", isLivePhotoStill: true)
        let cluster = exactCluster([kept, dropped], keeper: kept)

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [:]),
            clusters: [cluster],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [cluster])
        )

        XCTAssertEqual(plan.items.map(\.path), [dropped.path])
    }

    // AGENTS-INVARIANT: 14
    func testSharedLivePhotoMovSurvivesWhenDuplicateStillInSameClusterIsDeleted() {
        let kept = candidate("/lib/a/IMG_0001.HEIC", pairedPath: "/lib/a/IMG_0001.MOV", isLivePhotoStill: true)
        let dropped = candidate("/lib/a/IMG_0001 2.HEIC", pairedPath: "/lib/a/IMG_0001.MOV", isLivePhotoStill: true)
        let cluster = exactCluster([kept, dropped], keeper: kept)

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [kept.path: .keep, dropped.path: .delete]),
            clusters: [cluster],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [cluster])
        )

        XCTAssertEqual(plan.items.map(\.path), [dropped.path], "the surviving still shares IMG_0001.MOV, so the video must stay")
    }

    // AGENTS-INVARIANT: 14
    func testSharedLivePhotoMovSurvivesWhenAnotherClusterKeepsCoOwner() {
        let keptCoOwner = candidate("/lib/a/IMG_0001.HEIC", pairedPath: "/lib/a/IMG_0001.MOV", isLivePhotoStill: true)
        let otherDropped = candidate("/lib/c/IMG_0001.HEIC")
        let cluster1 = exactCluster([keptCoOwner, otherDropped], keeper: keptCoOwner)

        let keptWithOwnMov = candidate("/lib/b/IMG_0001.HEIC", pairedPath: "/lib/b/IMG_0001.MOV", isLivePhotoStill: true)
        let droppedCoOwner = candidate("/lib/a/IMG_0001 2.HEIC", pairedPath: "/lib/a/IMG_0001.MOV", isLivePhotoStill: true)
        let cluster2 = exactCluster([keptWithOwnMov, droppedCoOwner], keeper: keptWithOwnMov)

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [
                keptCoOwner.path: .keep,
                otherDropped.path: .delete,
                keptWithOwnMov.path: .keep,
                droppedCoOwner.path: .delete,
            ]),
            clusters: [cluster1, cluster2],
            configuration: configuration(),
            snapshot: testScanSnapshot(for: [cluster1, cluster2])
        )

        XCTAssertEqual(
            Set(plan.items.map(\.path)),
            [otherDropped.path, droppedCoOwner.path],
            "IMG_0001.MOV is still referenced by a surviving still in another cluster"
        )
    }

    // AGENTS-INVARIANT: 14
    func testSharedLivePhotoMovSurvivesWhenSingletonCoOwnerOutsideClustersSurvives() {
        let keptWithOwnMov = candidate("/lib/b/IMG_0001.HEIC", pairedPath: "/lib/b/IMG_0001.MOV", isLivePhotoStill: true)
        let droppedCoOwner = candidate("/lib/a/IMG_0001 2.HEIC", pairedPath: "/lib/a/IMG_0001.MOV", isLivePhotoStill: true)
        let cluster = exactCluster([keptWithOwnMov, droppedCoOwner], keeper: keptWithOwnMov)

        let snapshot = testScanSnapshot(
            for: [cluster],
            livePhotoPartnerOwners: [
                "/lib/a/IMG_0001.MOV": ["/lib/a/IMG_0001.HEIC", "/lib/a/IMG_0001 2.HEIC"],
                "/lib/b/IMG_0001.MOV": ["/lib/b/IMG_0001.HEIC"],
            ]
        )

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [keptWithOwnMov.path: .keep, droppedCoOwner.path: .delete]),
            clusters: [cluster],
            configuration: configuration(),
            snapshot: snapshot
        )

        XCTAssertEqual(
            plan.items.map(\.path),
            [droppedCoOwner.path],
            "singleton IMG_0001.HEIC outside clusters still owns IMG_0001.MOV"
        )
    }

    // AGENTS-INVARIANT: 14
    func testSharedLivePhotoMovGoesWhenAllCoOwnersDeletedAndKeptStillHasOwnMov() {
        let keptWithOwnMov = candidate("/lib/b/IMG_0001.HEIC", pairedPath: "/lib/b/IMG_0001.MOV", isLivePhotoStill: true)
        let dropped1 = candidate("/lib/a/IMG_0001.HEIC", pairedPath: "/lib/a/IMG_0001.MOV", isLivePhotoStill: true)
        let dropped2 = candidate("/lib/a/IMG_0001 2.HEIC", pairedPath: "/lib/a/IMG_0001.MOV", isLivePhotoStill: true)
        let cluster = exactCluster([keptWithOwnMov, dropped1, dropped2], keeper: keptWithOwnMov)

        let snapshot = testScanSnapshot(
            for: [cluster],
            livePhotoPartnerOwners: [
                "/lib/a/IMG_0001.MOV": [dropped1.path, dropped2.path],
                "/lib/b/IMG_0001.MOV": [keptWithOwnMov.path],
            ]
        )

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [
                keptWithOwnMov.path: .keep,
                dropped1.path: .delete,
                dropped2.path: .delete,
            ]),
            clusters: [cluster],
            configuration: configuration(),
            snapshot: snapshot
        )

        XCTAssertEqual(
            Set(plan.items.map(\.path)),
            [dropped1.path, dropped2.path, "/lib/a/IMG_0001.MOV"]
        )
    }

    // MARK: Sidecars

    // AGENTS-INVARIANT: 14
    func testSidecarSharedWithASurvivingRawPartnerSurvives() {
        let paired = candidate("/lib/a/X.jpg", pairedPath: "/lib/a/X.dng", sidecarPaths: ["/lib/a/X.xmp"])
        let lone = candidate("/lib/b/X.jpg")
        let cluster = exactCluster([paired, lone], keeper: lone)
        let snapshot = testScanSnapshot(
            for: [cluster],
            sidecarOwners: ["/lib/a/X.xmp": ["/lib/a/X.jpg", "/lib/a/X.dng"]]
        )

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [paired.path: .delete, lone.path: .keep]),
            clusters: [cluster],
            configuration: configuration(),
            snapshot: snapshot
        )

        XCTAssertEqual(plan.items.map(\.path), [paired.path], "the RAW stays, so the sidecar it shares stays")
    }

    // AGENTS-INVARIANT: 14
    func testMixedCaseSharedSidecarSurvivesWhenAnyOwnerIsKept() {
        let dropped = candidate("/lib/a/Photo.jpg", sidecarPaths: ["/lib/a/Photo.xmp"])
        let kept = candidate("/lib/b/Photo.jpg")
        let cluster = exactCluster([dropped, kept], keeper: kept)
        let snapshot = testScanSnapshot(
            for: [cluster],
            sidecarOwners: [
                "/lib/a/Photo.xmp": ["/lib/a/Photo.jpg"],
                "/lib/a/photo.xmp": ["/lib/a/photo.dng"],
            ]
        )

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [dropped.path: .delete, kept.path: .keep]),
            clusters: [cluster],
            configuration: configuration(),
            snapshot: snapshot
        )

        XCTAssertEqual(
            plan.items.map(\.path),
            [dropped.path],
            "photo.dng survives and owns the same sidecar path case-insensitively on APFS"
        )
    }

    /// On case-insensitive APFS `Photo.xmp` and `photo.xmp` are one file. When the scan reaches it
    /// under both spellings, the plan must name it once: a second item double-counts the footer and
    /// fails or goes stale after the first one moved the file to the Trash.
    // AGENTS-INVARIANT: 14
    func testOneSidecarReachedUnderTwoSpellingsIsPlannedOnce() {
        let jpeg = candidate("/lib/a/Photo.jpg", sidecarPaths: ["/lib/a/Photo.xmp"])
        let jpegKept = candidate("/lib/b/Photo.jpg")
        let raw = candidate("/lib/a/photo.dng", isRaw: true, sidecarPaths: ["/lib/a/photo.xmp"])
        let rawKept = candidate("/lib/c/photo.dng", isRaw: true)
        let clusters = [exactCluster([jpeg, jpegKept], keeper: jpegKept), exactCluster([raw, rawKept], keeper: rawKept)]
        let sameFile = FileIdentity(size: 42, digest: "one-xmp")
        let snapshot = testScanSnapshot(
            for: clusters,
            additionalIdentities: ["/lib/a/Photo.xmp": sameFile, "/lib/a/photo.xmp": sameFile]
        )

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [
                jpeg.path: .delete, jpegKept.path: .keep, raw.path: .delete, rawKept.path: .keep,
            ]),
            clusters: clusters,
            configuration: configuration(),
            snapshot: snapshot
        )

        let sidecarItems = plan.items.filter { $0.pairOrigin == .sidecar }
        XCTAssertEqual(sidecarItems.map(\.path), ["/lib/a/Photo.xmp"], "one file, one plan item")
        XCTAssertEqual(sidecarItems.map(\.sizeBytes).reduce(0, +), 42, "the footer counts the file's bytes once")
        XCTAssertEqual(
            Set(sidecarItems.first?.sidecarOwnerPaths ?? []),
            [jpeg.path, raw.path],
            "the item still records every owner, so revert and the executor see both"
        )
    }

    /// On a case-sensitive volume the two spellings are separate files with different contents,
    /// and both go when every owner goes.
    // AGENTS-INVARIANT: 14
    func testTwoDistinctSidecarsDifferingOnlyInCaseAreBothPlanned() {
        let jpeg = candidate("/lib/a/Photo.jpg", sidecarPaths: ["/lib/a/Photo.xmp"])
        let jpegKept = candidate("/lib/b/Photo.jpg")
        let raw = candidate("/lib/a/photo.dng", isRaw: true, sidecarPaths: ["/lib/a/photo.xmp"])
        let rawKept = candidate("/lib/c/photo.dng", isRaw: true)
        let clusters = [exactCluster([jpeg, jpegKept], keeper: jpegKept), exactCluster([raw, rawKept], keeper: rawKept)]
        let snapshot = testScanSnapshot(
            for: clusters,
            additionalIdentities: [
                "/lib/a/Photo.xmp": FileIdentity(size: 42, digest: "upper"),
                "/lib/a/photo.xmp": FileIdentity(size: 43, digest: "lower"),
            ]
        )

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [
                jpeg.path: .delete, jpegKept.path: .keep, raw.path: .delete, rawKept.path: .keep,
            ]),
            clusters: clusters,
            configuration: configuration(),
            snapshot: snapshot
        )

        XCTAssertEqual(
            plan.items.filter { $0.pairOrigin == .sidecar }.map(\.path).sorted(),
            ["/lib/a/Photo.xmp", "/lib/a/photo.xmp"]
        )
    }

    // MARK: Helpers

    private func candidate(
        _ path: String,
        isRaw: Bool = false,
        pairedPath: String? = nil,
        isLivePhotoStill: Bool = false,
        qualityScore: Double = 0.5,
        sidecarPaths: [String] = []
    ) -> PhotoCandidate {
        PhotoCandidate(
            path: path,
            size: 1_000,
            modificationTime: 0,
            qualityScore: qualityScore,
            isRaw: isRaw,
            isLivePhotoStill: isLivePhotoStill,
            pairedPath: pairedPath,
            sidecarPaths: sidecarPaths
        )
    }

    private func exactCluster(_ members: [PhotoCandidate], keeper: PhotoCandidate) -> DuplicateCluster {
        DuplicateCluster(
            kind: .exactDuplicate,
            members: members,
            suggestedKeeperIDs: [keeper.id],
            bytesIfPruned: 0,
            annotation: ClusterAnnotation(
                confidence: .high,
                matchReason: MatchReason(kind: .exactDuplicate),
                warnings: []
            )
        )
    }

    private func configuration() -> DeduplicateConfiguration {
        DeduplicateConfiguration(
            destinationPath: "/tmp/destination",
            treatRawJpegPairsAsUnit: true,
            treatLivePhotoPairsAsUnit: true
        )
    }
}
