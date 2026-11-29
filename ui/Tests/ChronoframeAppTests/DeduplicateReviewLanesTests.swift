import XCTest
@testable import ChronoframeApp
@testable import ChronoframeCore

final class DeduplicateReviewLanesTests: XCTestCase {
    private func photo(_ name: String) -> PhotoCandidate {
        PhotoCandidate(path: "/dest/\(name).jpg", size: 1, modificationTime: 0, mediaKind: .photo)
    }

    private func video(_ name: String) -> PhotoCandidate {
        PhotoCandidate(path: "/dest/\(name).mov", size: 1, modificationTime: 0, mediaKind: .video)
    }

    private func cluster(
        _ kind: ClusterKind,
        members: [PhotoCandidate],
        confidence: ConfidenceLevel?
    ) -> DuplicateCluster {
        DuplicateCluster(
            kind: kind,
            members: members,
            suggestedKeeperIDs: members.first.map { [$0.id] } ?? [],
            bytesIfPruned: 0,
            annotation: confidence.map {
                ClusterAnnotation(confidence: $0, matchReason: MatchReason(kind: kind))
            }
        )
    }

    private func eligible(_ name: String) -> DuplicateCluster {
        cluster(.exactDuplicate, members: [photo("\(name)a"), photo("\(name)b")], confidence: .high)
    }

    /// High confidence on the annotation, yet the planner gate refuses it:
    /// a perceptual video group is review-only.
    private func highButNotEligible(_ name: String) -> DuplicateCluster {
        cluster(.nearDuplicate, members: [video("\(name)a"), video("\(name)b")], confidence: .high)
    }

    private func uncertain(_ name: String) -> DuplicateCluster {
        cluster(.nearDuplicate, members: [photo("\(name)a"), photo("\(name)b")], confidence: .medium)
    }

    func testEligibleUnreviewedGroupsCountAsSafe() {
        let lanes = DeduplicateReviewLanes(
            clusters: [eligible("one"), eligible("two"), eligible("three")],
            reviewedIDs: []
        )
        XCTAssertEqual(lanes.safeGroupCount, 3)
        XCTAssertEqual(lanes.checkGroupCount, 0)
        XCTAssertEqual(lanes.reviewedGroupCount, 0)
    }

    // AGENTS-INVARIANT: 6
    func testNonEligibleGroupsNeverCountAsSafe() {
        let trap = highButNotEligible("trap")
        XCTAssertEqual(trap.annotation?.confidence, .high)
        XCTAssertFalse(DeduplicationPlanner.isAutomaticCommitEligible(trap))

        let lanes = DeduplicateReviewLanes(
            clusters: [trap, uncertain("soft"), eligible("sure")],
            reviewedIDs: []
        )
        XCTAssertEqual(lanes.safeGroupCount, 1)
        XCTAssertEqual(lanes.checkGroupCount, 2)

        // Even an injected "everything is eligible" closure only changes the count
        // through the closure; the default gate is the planner's.
        let onlyTrap = DeduplicateReviewLanes(clusters: [trap], reviewedIDs: [])
        XCTAssertEqual(onlyTrap.safeGroupCount, 0)
        XCTAssertEqual(onlyTrap.checkGroupCount, 1)
        XCTAssertNil(onlyTrap.safeText)
        XCTAssertNotNil(onlyTrap.checkText)
    }

    func testReviewedGroupsLeaveBothLanes() {
        let safe = eligible("safe")
        let soft = uncertain("soft")
        let other = uncertain("other")
        let lanes = DeduplicateReviewLanes(
            clusters: [safe, soft, other],
            reviewedIDs: [safe.id, soft.id]
        )
        XCTAssertEqual(lanes.safeGroupCount, 0)
        XCTAssertEqual(lanes.checkGroupCount, 1)
        XCTAssertEqual(lanes.reviewedGroupCount, 2)
    }

    func testTextsSingularPluralAndNil() {
        let one = DeduplicateReviewLanes(clusters: [eligible("a"), uncertain("b")], reviewedIDs: [])
        XCTAssertEqual(one.safeText, "1 group is a safe match. Accept it now.")
        XCTAssertEqual(one.checkText, "1 group is a look-alike or less certain. Take a look.")

        let many = DeduplicateReviewLanes(
            clusters: [eligible("a"), eligible("b"), uncertain("c"), uncertain("d"), uncertain("e")],
            reviewedIDs: []
        )
        XCTAssertEqual(many.safeText, "2 groups are safe matches. Accept them together.")
        XCTAssertEqual(many.checkText, "3 groups are look-alikes or less certain. Look at each one.")

        let onlySafe = DeduplicateReviewLanes(clusters: [eligible("a")], reviewedIDs: [])
        XCTAssertNil(onlySafe.checkText)
        let onlyCheck = DeduplicateReviewLanes(clusters: [uncertain("a")], reviewedIDs: [])
        XCTAssertNil(onlyCheck.safeText)

        let thousands = DeduplicateReviewLanes(
            clusters: (0..<1_200).map { eligible("g\($0)") },
            reviewedIDs: []
        )
        XCTAssertEqual(
            thousands.safeText,
            "\(1_200.formatted()) groups are safe matches. Accept them together."
        )
    }

    func testDoneTextOnlyWhenEverythingReviewed() {
        let a = eligible("a")
        let b = uncertain("b")

        let all = DeduplicateReviewLanes(clusters: [a, b], reviewedIDs: [a.id, b.id])
        XCTAssertEqual(all.doneText, "Every group has been reviewed.")
        XCTAssertNil(all.safeText)
        XCTAssertNil(all.checkText)

        let partial = DeduplicateReviewLanes(clusters: [a, b], reviewedIDs: [a.id])
        XCTAssertNil(partial.doneText)

        let none = DeduplicateReviewLanes(clusters: [a, b], reviewedIDs: [])
        XCTAssertNil(none.doneText)
    }

    func testCompactTextIsOneLineForEveryCombination() {
        func lanes(safe: Int, check: Int, reviewed: Int) -> DeduplicateReviewLanes {
            var clusters: [DuplicateCluster] = []
            var reviewedIDs: Set<DuplicateCluster.ID> = []
            var eligibleIDs: Set<DuplicateCluster.ID> = []
            for index in 0..<(safe + check + reviewed) {
                let cluster = DuplicateCluster(
                    kind: .exactDuplicate,
                    members: [PhotoCandidate(path: "/dest/c\(index).jpg", size: 1, modificationTime: 0, qualityScore: 1)],
                    suggestedKeeperIDs: [],
                    bytesIfPruned: 0
                )
                clusters.append(cluster)
                if index < safe { eligibleIDs.insert(cluster.id) }
                if index >= safe + check { reviewedIDs.insert(cluster.id) }
            }
            return DeduplicateReviewLanes(clusters: clusters, reviewedIDs: reviewedIDs) { eligibleIDs.contains($0.id) }
        }

        XCTAssertEqual(lanes(safe: 1, check: 0, reviewed: 0).compactText, "1 safe match")
        XCTAssertEqual(lanes(safe: 3, check: 0, reviewed: 0).compactText, "3 safe matches")
        XCTAssertEqual(lanes(safe: 0, check: 1, reviewed: 0).compactText, "1 group to check")
        XCTAssertEqual(lanes(safe: 2, check: 4, reviewed: 1).compactText, "2 safe matches · 4 groups to check")
        XCTAssertEqual(lanes(safe: 0, check: 0, reviewed: 2).compactText, "Every group has been reviewed")
        XCTAssertNil(lanes(safe: 0, check: 0, reviewed: 0).compactText)
    }

    /// Heights the group list can be given, for a review area of `reviewHeight`
    /// once the restored-review banner, the lanes bar and the commit footer have
    /// taken their share.
    private func bodyHeights() -> [(body: CGFloat, hasBar: Bool, hasBanner: Bool)] {
        let footer: CGFloat = 150
        let bar = DesignTokens.DeduplicateLayout.compactLanesBarMinHeight
        let banner: CGFloat = 44
        var rows: [(CGFloat, Bool, Bool)] = []
        for review in stride(from: 300.0, through: 2_000.0, by: 7.0) {
            for hasBar in [false, true] {
                for hasBanner in [false, true] {
                    let body = max(0, review - footer - (hasBar ? bar : 0) - (hasBanner ? banner : 0))
                    rows.append((body, hasBar, hasBanner))
                }
            }
        }
        return rows
    }

    func testCompactListStaysWithinItsRangeWithAndWithoutBarAndBanner() {
        let minimum = DesignTokens.DeduplicateLayout.compactClusterListMinHeight
        let maximum = DesignTokens.DeduplicateLayout.compactClusterListMaxHeight
        for row in bodyHeights() {
            let list = DeduplicateReviewLayout.compactClusterListHeight(forBodyHeight: row.body)
            let context = "body \(row.body), bar \(row.hasBar), banner \(row.hasBanner)"
            XCTAssertGreaterThanOrEqual(list, minimum, context)
            XCTAssertLessThanOrEqual(list, maximum, context)
        }
    }

    func testCompactListLeavesThePreviewItsFloorWhereSpaceAllows() {
        let minimum = DesignTokens.DeduplicateLayout.compactClusterListMinHeight
        let floor = DesignTokens.DeduplicateLayout.compactPreviewMinHeight
        for row in bodyHeights() where row.body >= minimum + floor + 1 {
            let list = DeduplicateReviewLayout.compactClusterListHeight(forBodyHeight: row.body)
            XCTAssertGreaterThanOrEqual(
                row.body - list - 1,
                floor,
                "body \(row.body), bar \(row.hasBar), banner \(row.hasBanner)"
            )
        }
    }

    func testCompactListNeverShrinksAsTheBodyGrows() {
        var previous: CGFloat = 0
        for body in stride(from: 0.0, through: 2_000.0, by: 3.0) {
            let list = DeduplicateReviewLayout.compactClusterListHeight(forBodyHeight: body)
            XCTAssertGreaterThanOrEqual(list, previous, "body \(body)")
            previous = list
        }
    }

    func testEmptyClustersGiveNoText() {
        let lanes = DeduplicateReviewLanes(clusters: [], reviewedIDs: [])
        XCTAssertEqual(lanes.safeGroupCount, 0)
        XCTAssertEqual(lanes.checkGroupCount, 0)
        XCTAssertEqual(lanes.reviewedGroupCount, 0)
        XCTAssertNil(lanes.safeText)
        XCTAssertNil(lanes.checkText)
        XCTAssertNil(lanes.doneText)
    }

    func testLaneIdentifiersMatchContract() {
        XCTAssertEqual(AccessibilityIdentifiers.dedupeLanes, "dedupe.lanes")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeLanesAcceptSafe, "dedupe.lanes.acceptSafe")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeLanesQuickReview, "dedupe.lanes.quickReview")
    }

    // MARK: - Three lanes (FRX C-13)

    /// Reviewed groups first, then the lane each remaining group belongs to.
    private func threeLaneFixture() -> (clusters: [DuplicateCluster], reviewed: Set<DuplicateCluster.ID>, lane: (DuplicateCluster) -> DeduplicateReviewLane) {
        let identical = [eligible("i1"), eligible("i2")]
        let nearly = [eligible("n1"), eligible("n2"), eligible("n3")]
        let look = [uncertain("l1"), uncertain("l2"), uncertain("l3"), uncertain("l4")]
        let reviewedIdentical = eligible("ri")
        var laneByID: [DuplicateCluster.ID: DeduplicateReviewLane] = [reviewedIdentical.id: .identical]
        identical.forEach { laneByID[$0.id] = .identical }
        nearly.forEach { laneByID[$0.id] = .nearlyIdentical }
        look.forEach { laneByID[$0.id] = .lookAtEach }
        return (
            identical + nearly + look + [reviewedIdentical],
            [reviewedIdentical.id],
            { laneByID[$0.id] ?? .lookAtEach }
        )
    }

    func testIdenticalAndNearlyIdenticalCountsSumToSafe() {
        let fixture = threeLaneFixture()
        let lanes = DeduplicateReviewLanes(clusters: fixture.clusters, reviewedIDs: fixture.reviewed, lane: fixture.lane)

        XCTAssertEqual(lanes.identicalGroupCount, 2, "A reviewed group leaves its lane")
        XCTAssertEqual(lanes.nearlyIdenticalGroupCount, 3)
        XCTAssertEqual(lanes.safeGroupCount, lanes.identicalGroupCount + lanes.nearlyIdenticalGroupCount)
        XCTAssertEqual(lanes.checkGroupCount, 4)
        XCTAssertEqual(lanes.reviewedGroupCount, 1)

        // A group the planner refuses to auto-select is never counted in a safe lane,
        // even if the lane closure were to claim it.
        let trap = highButNotEligible("trap")
        let guarded = DeduplicateReviewLanes(clusters: [trap], reviewedIDs: []) { _ in .identical }
        XCTAssertEqual(guarded.safeGroupCount, 0)
        XCTAssertEqual(guarded.identicalGroupCount, 0)
        XCTAssertEqual(guarded.checkGroupCount, 1)
    }

    func testIdenticalSentenceCarriesFilesAndBytes() {
        let fixture = threeLaneFixture()
        let lanes = DeduplicateReviewLanes(clusters: fixture.clusters, reviewedIDs: fixture.reviewed, lane: fixture.lane)
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        let bytes: Int64 = 5_000_000

        XCTAssertEqual(
            lanes.identicalText(files: 6, bytes: bytes),
            "2 safe groups are identical copies. Accept them together: 6 files, \(formatter.string(fromByteCount: bytes))."
        )
        XCTAssertEqual(
            lanes.nearlyIdenticalText,
            "3 safe groups are nearly identical. Look through them quickly."
        )

        let one = DeduplicateReviewLanes(clusters: [eligible("a")], reviewedIDs: []) { _ in .identical }
        XCTAssertEqual(
            one.identicalText(files: 1, bytes: bytes),
            "1 safe group is identical copies. Accept it now: 1 file, \(formatter.string(fromByteCount: bytes))."
        )
        let oneNearly = DeduplicateReviewLanes(clusters: [eligible("a")], reviewedIDs: []) { _ in .nearlyIdentical }
        XCTAssertEqual(oneNearly.nearlyIdenticalText, "1 safe group is nearly identical. Look through it quickly.")

        let thousands = DeduplicateReviewLanes(
            clusters: (0..<1_200).map { eligible("g\($0)") },
            reviewedIDs: []
        ) { _ in .identical }
        XCTAssertEqual(
            thousands.identicalText(files: 2_400, bytes: bytes),
            "\(1_200.formatted()) safe groups are identical copies. Accept them together: \(2_400.formatted()) files, \(formatter.string(fromByteCount: bytes))."
        )

        // The identical-lane sentence still says "safe", the word the Safe tier uses (D-FRX-12).
        XCTAssertTrue(lanes.identicalText(files: 6, bytes: bytes)?.localizedCaseInsensitiveContains("safe") == true)
    }

    func testRowsWithZeroGroupsAreOmitted() {
        let onlyLook = DeduplicateReviewLanes(clusters: [uncertain("a"), uncertain("b")], reviewedIDs: []) { _ in .lookAtEach }
        XCTAssertNil(onlyLook.identicalText(files: 0, bytes: 0))
        XCTAssertNil(onlyLook.nearlyIdenticalText)
        XCTAssertEqual(onlyLook.checkText, "2 groups are look-alikes or less certain. Look at each one.")

        let onlyIdentical = DeduplicateReviewLanes(clusters: [eligible("a")], reviewedIDs: []) { _ in .identical }
        XCTAssertNotNil(onlyIdentical.identicalText(files: 1, bytes: 10_000_000))
        XCTAssertNil(onlyIdentical.nearlyIdenticalText)
        XCTAssertNil(onlyIdentical.checkText)

        let reviewedOne = eligible("r")
        let everythingReviewed = DeduplicateReviewLanes(clusters: [reviewedOne], reviewedIDs: [reviewedOne.id]) { _ in .identical }
        XCTAssertNil(everythingReviewed.identicalText(files: 0, bytes: 0))

        XCTAssertEqual(
            DeduplicateReviewLanes.promiseLine,
            "Chronoframe always suggests keeping one photo in every group."
        )
    }

    func testCompactTextListsThreeLanes() {
        let fixture = threeLaneFixture()
        let all = DeduplicateReviewLanes(clusters: fixture.clusters, reviewedIDs: fixture.reviewed, lane: fixture.lane)
        XCTAssertEqual(all.compactText, "\(2.formatted()) identical · \(3.formatted()) nearly identical · \(4.formatted()) to check")

        let noNearly = DeduplicateReviewLanes(
            clusters: [eligible("a"), uncertain("b")], reviewedIDs: []
        ) { $0.members.first?.path.contains("/dest/a") == true ? .identical : .lookAtEach }
        XCTAssertEqual(noNearly.compactText, "1 identical · 1 to check")

        let onlyNearly = DeduplicateReviewLanes(clusters: [eligible("a")], reviewedIDs: []) { _ in .nearlyIdentical }
        XCTAssertEqual(onlyNearly.compactText, "1 nearly identical")

        let finished = eligible("f")
        let done = DeduplicateReviewLanes(clusters: [finished], reviewedIDs: [finished.id]) { _ in .identical }
        XCTAssertEqual(done.compactText, "Every group has been reviewed")
    }
}
