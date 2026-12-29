import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

final class DeduplicateSessionStoreTests: XCTestCase {
    /// A moved folder keeps one row, with the runs of both paths.
    @MainActor
    func testMovingARecentFolderOntoAnExistingRowAddsTheirRuns() throws {
        let suite = "DeduplicateMoveRecord-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let history = UserDefaultsDeduplicateRunHistoryStore(defaults: defaults)
        for (path, deleted, time) in [("/new", 2, 100.0), ("/other", 1, 200.0), ("/old", 3, 300.0)] {
            _ = history.recordRun(
                destinationPath: path,
                summary: DeduplicateCommitSummary(
                    deletedCount: deleted, failedCount: 0, bytesReclaimed: Int64(deleted), receiptPath: nil,
                    hardDelete: false
                ),
                completedAt: Date(timeIntervalSince1970: time)
            )
        }

        let records = history.moveRecord(from: "/old", to: "/new")

        XCTAssertEqual(records.map(\.folderPath), ["/new", "/other"])
        XCTAssertEqual(records.first?.runCount, 2)
        XCTAssertEqual(records.first?.totalDeletedCount, 5)
        XCTAssertEqual(records.first?.totalBytesReclaimed, 5)
        XCTAssertEqual(records.first?.lastDeletedCount, 3, "The later run is the last one")
        XCTAssertEqual(history.load(), records)
    }

    // MARK: - Trial refusals (free-trial step 5, T13)

    /// A refused cleanup must reach the unlock sheet, not read as a failure.
    ///
    /// The dedupe workspace has its own store, so a refusal here has to be
    /// surfaced here — and the reviewed clusters must survive, so unlocking
    /// and pressing Clean Up again re-commits the plan the customer already
    /// approved instead of making them scan and review from scratch.
    @MainActor
    func testRefusedCommitPausesTheReviewAndOffersTheUnlock() async throws {
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [
                PhotoCandidate(path: "/dest/keep.jpg", size: 20, modificationTime: 0),
                PhotoCandidate(path: "/dest/delete.jpg", size: 10, modificationTime: 0),
            ],
            suggestedKeeperIDs: ["/dest/keep.jpg"],
            bytesIfPruned: 10
        )
        let refusal = TrialRefusal(meter: .dedupe, requested: 1, remaining: 0)
        let engine = MockDeduplicateEngine(clusters: [cluster])
        engine.commitError = TrialAuthorizationError(refusal: .allowanceSpent(refusal))

        let store = DeduplicateSessionStore(engine: engine)
        let configuration = DeduplicateConfiguration(destinationPath: "/dest")
        store.startScan(configuration: configuration)
        let reviewed = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(reviewed)
        store.acceptSuggestionsForCluster(cluster)
        store.commitReviewed(configuration: configuration)

        let refused = await waitForCondition { store.lastRefusal != nil }
        XCTAssertTrue(refused)

        XCTAssertEqual(store.lastRefusal, .allowanceSpent(refusal))
        XCTAssertEqual(store.status, .idle, "A refused commit did not fail; it did not happen")
        XCTAssertFalse(
            store.clusters.isEmpty,
            "The review must survive so the customer does not have to scan again after unlocking"
        )
        XCTAssertTrue(store.hasPausedReview, "The workspace is back in a paused review")
    }

    /// An ordinary commit failure still reads as a failure, so the unlock sheet
    /// cannot swallow a real problem.
    @MainActor
    func testOrdinaryCommitFailureIsStillAFailure() async throws {
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [
                PhotoCandidate(path: "/dest/keep.jpg", size: 20, modificationTime: 0),
                PhotoCandidate(path: "/dest/delete.jpg", size: 10, modificationTime: 0),
            ],
            suggestedKeeperIDs: ["/dest/keep.jpg"],
            bytesIfPruned: 10
        )
        let engine = MockDeduplicateEngine(clusters: [cluster])
        engine.commitError = TestFailure.expectedFailure("trash unavailable")

        let store = DeduplicateSessionStore(engine: engine)
        let configuration = DeduplicateConfiguration(destinationPath: "/dest")
        store.startScan(configuration: configuration)
        _ = await waitForCondition { store.status == .readyToReview }
        store.acceptSuggestionsForCluster(cluster)
        store.commitReviewed(configuration: configuration)

        let failed = await waitForCondition {
            if case .failed = store.status { return true }
            return false
        }
        XCTAssertTrue(failed)
        XCTAssertNil(store.lastRefusal)
    }

    /// Dismissing clears the refusal and commits nothing.
    @MainActor
    func testDismissingTheDedupeRefusalCommitsNothing() async throws {
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [
                PhotoCandidate(path: "/dest/keep.jpg", size: 20, modificationTime: 0),
                PhotoCandidate(path: "/dest/delete.jpg", size: 10, modificationTime: 0),
            ],
            suggestedKeeperIDs: ["/dest/keep.jpg"],
            bytesIfPruned: 10
        )
        let engine = MockDeduplicateEngine(clusters: [cluster])
        engine.commitError = TrialAuthorizationError(refusal: .requiresUnlock)

        let store = DeduplicateSessionStore(engine: engine)
        let configuration = DeduplicateConfiguration(destinationPath: "/dest")
        store.startScan(configuration: configuration)
        _ = await waitForCondition { store.status == .readyToReview }
        store.acceptSuggestionsForCluster(cluster)
        store.commitReviewed(configuration: configuration)
        _ = await waitForCondition { store.lastRefusal != nil }

        store.dismissRefusal()

        XCTAssertNil(store.lastRefusal)
        XCTAssertNil(store.commitSummary, "Dismissing must not commit anything")
    }

    @MainActor
    // AGENTS-INVARIANT: 17
    func testPreparedDialogPlanIsExactEngineCommitPlan() async throws {
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [
                PhotoCandidate(path: "/dest/keep.jpg", size: 20, modificationTime: 0),
                PhotoCandidate(path: "/dest/delete.jpg", size: 10, modificationTime: 0),
            ],
            suggestedKeeperIDs: ["/dest/keep.jpg"],
            bytesIfPruned: 10
        )
        let engine = MockDeduplicateEngine(clusters: [cluster])
        let store = DeduplicateSessionStore(engine: engine)
        let configuration = DeduplicateConfiguration(destinationPath: "/dest")
        store.startScan(configuration: configuration)
        _ = await waitForCondition { store.status == .readyToReview }
        store.acceptSuggestionsForCluster(cluster)

        let dialogPlan = store.prepareReviewedCommitPlan()
        store.commitReviewed(configuration: configuration)

        XCTAssertEqual(engine.lastCommitPlan, dialogPlan)
        XCTAssertEqual(dialogPlan.count, 1)
        XCTAssertEqual(dialogPlan.totalBytes, 10)
    }
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = temporaryDefaultsSuiteName("DeduplicateSessionStoreTests")
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    /// `currentDeletionPlan()` and its derived `pendingDeleteCount` /
    /// `totalRecoverableBytes` must reflect pair expansion: a delete decision
    /// on one member pulls in its RAW / Live-Photo partner even when that
    /// partner is not itself a cluster member. (The commit footer scopes to
    /// `reviewedDeletionPlan()`; this test pins the underlying plan contract
    /// both paths share.) Constructs a cluster whose pair-expanded MOV partner
    /// is NOT a cluster member, then asserts the count + bytes include it.
    @MainActor
    func testCurrentDeletionPlanIncludesPairExpandedPartners() async throws {
        let clusterID = UUID()
        let heic = PhotoCandidate(
            path: "/dest/IMG.HEIC",
            size: 100,
            modificationTime: 0,
            isLivePhotoStill: true,
            pairedPath: "/dest/IMG.MOV"
        )
        let other = PhotoCandidate(
            path: "/dest/OTHER.HEIC",
            size: 50,
            modificationTime: 0,
            qualityScore: 0.9,
            isLivePhotoStill: true,
            pairedPath: "/dest/OTHER.MOV"
        )
        let cluster = DuplicateCluster(
            id: clusterID,
            kind: .burst,
            members: [heic, other],
            suggestedKeeperIDs: ["/dest/OTHER.HEIC"],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .burst))
        )

        let engine = MockDeduplicateEngine(
            clusters: [cluster],
            summary: DeduplicateSummary(totalCandidatesScanned: 2)
        )
        let store = DeduplicateSessionStore(engine: engine)
        let configuration = DeduplicateConfiguration(
            destinationPath: "/dest",
            treatRawJpegPairsAsUnit: true,
            treatLivePhotoPairsAsUnit: true
        )

        store.startScan(configuration: configuration)
        let scanned = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(scanned)
        XCTAssertEqual(store.clusters.count, 1)

        // The session store accepts suggestions on scan complete, so
        // OTHER.HEIC is keep and IMG.HEIC is delete by default.
        let plan = store.currentDeletionPlan()
        XCTAssertEqual(plan.count, 2, "Plan must include the MOV partner via pair expansion")
        let paths = Set(plan.pathsToDelete)
        XCTAssertTrue(paths.contains("/dest/IMG.HEIC"))
        XCTAssertTrue(paths.contains("/dest/IMG.MOV"))
        XCTAssertEqual(store.pendingDeleteCount, plan.count, "pendingDeleteCount must mirror the plan count")
        XCTAssertEqual(store.totalRecoverableBytes, plan.totalBytes, "totalRecoverableBytes must mirror the plan total")
    }

    @MainActor
    func testSecurityScopeClosesAfterScanAndCommitCompletion() async throws {
        let scanTracker = SecurityScopeCloseTracker()
        let commitTracker = SecurityScopeCloseTracker()
        let engine = MockDeduplicateEngine(
            summary: DeduplicateSummary(totalCandidatesScanned: 0),
            commitEvents: [
                .started(totalToDelete: 0),
                .complete(DeduplicateCommitSummary(
                    deletedCount: 0,
                    failedCount: 0,
                    bytesReclaimed: 0,
                    receiptPath: nil,
                    hardDelete: false
                )),
            ]
        )
        let store = DeduplicateSessionStore(engine: engine)
        let configuration = DeduplicateConfiguration(destinationPath: "/dest")

        store.startScan(configuration: configuration, securityScope: scanTracker.makeScope())
        let scanned = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(scanned)
        XCTAssertEqual(scanTracker.closeCount, 1)

        store.commitReviewed(configuration: configuration, securityScope: commitTracker.makeScope())
        let committed = await waitForCondition { store.status == .completed }
        XCTAssertTrue(committed)
        XCTAssertEqual(commitTracker.closeCount, 1)
        store.reset()
        XCTAssertEqual(commitTracker.closeCount, 1, "Reset after completion must not double-close the security scope")
    }

    @MainActor
    func testSecurityScopeStaysOpenDuringReviewForThumbnailsAndClosesOnCommitOrReset() async throws {
        let scanTracker = SecurityScopeCloseTracker()
        let commitTracker = SecurityScopeCloseTracker()
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [
                PhotoCandidate(path: "/dest/a.jpg", size: 100, modificationTime: 0),
                PhotoCandidate(path: "/dest/b.jpg", size: 100, modificationTime: 0),
            ],
            suggestedKeeperIDs: ["/dest/a.jpg"],
            bytesIfPruned: 100
        )
        let engine = MockDeduplicateEngine(
            summary: DeduplicateSummary(
                totalCandidatesScanned: 2,
                scanSnapshot: testScanSnapshot(for: [cluster])
            ),
            commitEvents: [
                .started(totalToDelete: 1),
                .complete(DeduplicateCommitSummary(
                    deletedCount: 1,
                    failedCount: 0,
                    bytesReclaimed: 100,
                    receiptPath: nil,
                    hardDelete: false
                )),
            ]
        )
        engine.clustersToEmit = [cluster]
        let store = DeduplicateSessionStore(engine: engine)
        let configuration = DeduplicateConfiguration(destinationPath: "/dest")

        store.startScan(configuration: configuration, securityScope: scanTracker.makeScope())
        let scanned = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(scanned)
        XCTAssertEqual(
            scanTracker.closeCount,
            0,
            "Review screen must retain the scan security scope while clusters are open for preview (CF-26)"
        )

        store.approveCluster(cluster.id)
        store.commitReviewed(configuration: configuration, securityScope: commitTracker.makeScope())
        XCTAssertEqual(scanTracker.closeCount, 1, "Starting commit closes the review scope and adopts the commit scope")
        let committed = await waitForCondition { store.status == .completed }
        XCTAssertTrue(committed)
        XCTAssertEqual(commitTracker.closeCount, 1)

        // Positive + Negative: pause closes the review scope; resume installs a fresh scope;
        // resume when NOT paused immediately closes any passed scope instead of leaking it.
        let idleResumeTracker = SecurityScopeCloseTracker()
        store.resumePausedReview(securityScope: idleResumeTracker.makeScope())
        XCTAssertEqual(idleResumeTracker.closeCount, 1, "Non-paused resume must close passed scope immediately")

        let scan2Tracker = SecurityScopeCloseTracker()
        let resumeTracker = SecurityScopeCloseTracker()
        store.startScan(configuration: configuration, securityScope: scan2Tracker.makeScope())
        let rescanned = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(rescanned)
        XCTAssertEqual(scan2Tracker.closeCount, 0)

        store.pauseReview()
        XCTAssertEqual(scan2Tracker.closeCount, 1, "Pausing a review closes the scan scope")

        store.resumePausedReview(securityScope: resumeTracker.makeScope())
        XCTAssertEqual(store.status, .readyToReview)
        XCTAssertEqual(resumeTracker.closeCount, 0, "Resumed review keeps the fresh scope open for previews")

        store.reset()
        XCTAssertEqual(resumeTracker.closeCount, 1, "Reset closes the resumed review scope")
    }

    /// Finding #2: the scan's complete reverse sidecar-ownership map must be
    /// forwarded to the executor at commit, so the deletion gate can see
    /// owners that are not duplicate-cluster members.
    @MainActor
    func testCommitForwardsScanSidecarOwnersToEngine() async throws {
        let owners: [String: Set<String>] = ["/dest/A.xmp": ["/dest/A.jpg", "/dest/A.heic"]]
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [
                PhotoCandidate(path: "/dest/A.jpg", size: 100, modificationTime: 0, sidecarPaths: ["/dest/A.xmp"]),
                PhotoCandidate(path: "/dest/B.jpg", size: 100, modificationTime: 0),
            ],
            suggestedKeeperIDs: ["/dest/B.jpg"],
            bytesIfPruned: 100
        )
        let engine = MockDeduplicateEngine(
            clusters: [cluster],
            summary: DeduplicateSummary(
                totalCandidatesScanned: 2,
                sidecarOwners: owners,
                scanSnapshot: testScanSnapshot(for: [cluster], sidecarOwners: owners)
            ),
            commitEvents: [
                .started(totalToDelete: 0),
                .complete(DeduplicateCommitSummary(
                    deletedCount: 0,
                    failedCount: 0,
                    bytesReclaimed: 0,
                    receiptPath: nil,
                    hardDelete: false
                )),
            ]
        )
        let store = DeduplicateSessionStore(engine: engine)
        let configuration = DeduplicateConfiguration(destinationPath: "/dest")

        store.startScan(configuration: configuration)
        let scanned = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(scanned)

        store.acceptSuggestionsForCluster(cluster)
        store.commitReviewed(configuration: configuration)
        let committed = await waitForCondition { store.status == .completed }
        XCTAssertTrue(committed)

        XCTAssertFalse(engine.lastCommitPlan?.items.contains(where: { $0.path == "/dest/A.xmp" }) == true)
    }

    /// Finding #1: an `.itemStale` commit event surfaces as a non-fatal
    /// warning (the file was deliberately preserved) and still advances the
    /// progress counter.
    @MainActor
    func testItemStaleEventSurfacesAsWarning() async throws {
        let engine = MockDeduplicateEngine(
            summary: DeduplicateSummary(totalCandidatesScanned: 1),
            commitEvents: [
                .started(totalToDelete: 1),
                .itemStale(originalPath: "/dest/changed.jpg", reason: "changed on disk"),
                .complete(DeduplicateCommitSummary(
                    deletedCount: 0,
                    failedCount: 0,
                    bytesReclaimed: 0,
                    receiptPath: nil,
                    hardDelete: false
                )),
            ]
        )
        let store = DeduplicateSessionStore(engine: engine)
        let configuration = DeduplicateConfiguration(destinationPath: "/dest")

        store.startScan(configuration: configuration)
        let scanned = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(scanned)

        store.commitReviewed(configuration: configuration)
        let committed = await waitForCondition { store.status == .completed }
        XCTAssertTrue(committed)

        let warnings = store.issues.filter { $0.severity == .warning }
        XCTAssertEqual(warnings.count, 1)
        XCTAssertEqual(warnings.first?.path, "/dest/changed.jpg")
        XCTAssertFalse(
            store.issues.contains { $0.severity == .error },
            "A stale (preserved) item must not be reported as an error"
        )
    }

    /// The same plan-driven count must reflect a user toggle in real
    /// time: flipping the JPEG from delete back to keep removes both
    /// the JPEG and its RAW partner from the count.
    @MainActor
    func testCurrentDeletionPlanReactsToDecisionFlips() async throws {
        let clusterID = UUID()
        let raw = PhotoCandidate(
            path: "/dest/IMG.CR2",
            size: 200,
            modificationTime: 0,
            qualityScore: 0.5,
            isRaw: true,
            pairedPath: "/dest/IMG.JPG"
        )
        let jpeg = PhotoCandidate(
            path: "/dest/IMG.JPG",
            size: 100,
            modificationTime: 0,
            qualityScore: 0.4,
            pairedPath: "/dest/IMG.CR2"
        )
        let other = PhotoCandidate(
            path: "/dest/OTHER.JPG",
            size: 50,
            modificationTime: 0,
            qualityScore: 0.9
        )
        let cluster = DuplicateCluster(
            id: clusterID,
            kind: .nearDuplicate,
            members: [raw, jpeg, other],
            suggestedKeeperIDs: ["/dest/OTHER.JPG"],
            bytesIfPruned: 300,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .nearDuplicate))
        )
        let engine = MockDeduplicateEngine(clusters: [cluster])
        let store = DeduplicateSessionStore(engine: engine)
        store.startScan(configuration: DeduplicateConfiguration(
            destinationPath: "/dest",
            treatRawJpegPairsAsUnit: true,
            treatLivePhotoPairsAsUnit: true
        ))
        _ = await waitForCondition { store.status == .readyToReview }

        // Default after suggestions: keep OTHER.JPG, delete RAW + JPEG.
        XCTAssertEqual(store.pendingDeleteCount, 2)
        XCTAssertEqual(store.totalRecoverableBytes, 300)

        // User explicitly flips the JPEG to keep — pair Keep-wins must
        // also protect the RAW partner.
        store.setDecision(.keep, forPath: "/dest/IMG.JPG")
        XCTAssertEqual(store.pendingDeleteCount, 0, "Pair Keep-wins must drop both RAW and JPEG from the plan")
        XCTAssertEqual(store.totalRecoverableBytes, 0)
    }

    @MainActor
    func testDefaultSuggestionsKeepOnlyOnePrimaryAndPreservePairWhenEnabled() async throws {
        let raw = PhotoCandidate(
            path: "/dest/IMG.CR2",
            size: 200,
            modificationTime: 0,
            qualityScore: 0.9,
            isRaw: true,
            pairedPath: "/dest/IMG.JPG"
        )
        let jpeg = PhotoCandidate(
            path: "/dest/IMG.JPG",
            size: 100,
            modificationTime: 0,
            qualityScore: 0.8,
            pairedPath: "/dest/IMG.CR2"
        )
        let other = PhotoCandidate(
            path: "/dest/OTHER.JPG",
            size: 50,
            modificationTime: 0,
            qualityScore: 0.7
        )
        let cluster = DuplicateCluster(
            kind: .nearDuplicate,
            members: [raw, jpeg, other],
            suggestedKeeperIDs: [raw.path],
            bytesIfPruned: 150,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .nearDuplicate))
        )
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [cluster]))

        store.startScan(configuration: DeduplicateConfiguration(
            destinationPath: "/dest",
            treatRawJpegPairsAsUnit: true
        ))
        _ = await waitForCondition { store.status == .readyToReview }

        XCTAssertEqual(store.decisions.byPath[raw.path], .keep)
        XCTAssertEqual(store.decisions.byPath[jpeg.path], .keep, "Pair partner should be kept with the suggested primary")
        XCTAssertEqual(store.decisions.byPath[other.path], .delete)
        XCTAssertEqual(store.pendingDeleteCount, 1)
        XCTAssertEqual(store.totalRecoverableBytes, 50)
    }

    @MainActor
    func testDefaultSuggestionsDeletePairPartnerWhenPairingDisabled() async throws {
        let raw = PhotoCandidate(
            path: "/dest/IMG.CR2",
            size: 200,
            modificationTime: 0,
            qualityScore: 0.9,
            isRaw: true,
            pairedPath: "/dest/IMG.JPG"
        )
        let jpeg = PhotoCandidate(
            path: "/dest/IMG.JPG",
            size: 100,
            modificationTime: 0,
            qualityScore: 0.8,
            pairedPath: "/dest/IMG.CR2"
        )
        let other = PhotoCandidate(
            path: "/dest/OTHER.JPG",
            size: 50,
            modificationTime: 0,
            qualityScore: 0.7
        )
        let cluster = DuplicateCluster(
            kind: .nearDuplicate,
            members: [raw, jpeg, other],
            suggestedKeeperIDs: [raw.path],
            bytesIfPruned: 150,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .nearDuplicate))
        )
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [cluster]))

        store.startScan(configuration: DeduplicateConfiguration(
            destinationPath: "/dest",
            treatRawJpegPairsAsUnit: false
        ))
        _ = await waitForCondition { store.status == .readyToReview }

        XCTAssertEqual(store.decisions.byPath[raw.path], .keep)
        XCTAssertEqual(store.decisions.byPath[jpeg.path], .delete)
        XCTAssertEqual(store.decisions.byPath[other.path], .delete)
        XCTAssertEqual(store.pendingDeleteCount, 2)
        XCTAssertEqual(store.totalRecoverableBytes, 150)
    }

    /// Defense-in-depth: a non-exact *video* cluster annotated high confidence
    /// must stay review-only in every lane, because perceptual video matching is
    /// never auto-accepted. The exact video cluster is still accepted.
    @MainActor
    func testAcceptInLaneSkipsNonExactVideoCluster() async throws {
        let exactVideo = DuplicateCluster(
            kind: .exactDuplicate,
            members: [
                PhotoCandidate(path: "/dest/exact-a.mp4", size: 100, modificationTime: 0, mediaKind: .video),
                PhotoCandidate(path: "/dest/exact-b.mp4", size: 100, modificationTime: 0, mediaKind: .video),
            ],
            suggestedKeeperIDs: ["/dest/exact-a.mp4"],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
        )
        let perceptualVideo = DuplicateCluster(
            kind: .nearDuplicate,
            members: [
                PhotoCandidate(path: "/dest/near-a.mp4", size: 100, modificationTime: 0, mediaKind: .video),
                PhotoCandidate(path: "/dest/near-b.mp4", size: 100, modificationTime: 0, mediaKind: .video),
            ],
            suggestedKeeperIDs: ["/dest/near-a.mp4"],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .nearDuplicate))
        )
        let (store, _) = await scannedLaneStore([exactVideo, perceptualVideo])

        for lane in DeduplicateReviewLane.allCases {
            store.acceptSuggestions(in: lane)
        }

        // Suggested decisions are pre-populated for every cluster as a plan
        // preview, so the safety signal is approval, not the raw decision map.
        XCTAssertTrue(store.approvedClusterIDs.contains(exactVideo.id))
        XCTAssertFalse(store.approvedClusterIDs.contains(perceptualVideo.id))
    }

    @MainActor
    func testAcceptInLaneDoesNothingWhenEveryGroupInTheLaneIsReviewed() async throws {
        let first = laneCluster("first", lane: .identical, deletes: 1)
        let second = laneCluster("second", lane: .identical, deletes: 1)
        let (store, _) = await scannedLaneStore([first, second])
        store.setDecision(.delete, forPath: "/dest/first/keep.jpg")
        store.setDecision(.keep, forPath: "/dest/first/d1.jpg")
        store.setDecision(.delete, forPath: "/dest/second/keep.jpg")
        store.setDecision(.keep, forPath: "/dest/second/d1.jpg")
        let decisionsBefore = store.decisions
        let approvedBefore = store.approvedClusterIDs
        XCTAssertEqual(approvedBefore, [first.id, second.id])

        store.acceptSuggestions(in: .identical)

        XCTAssertEqual(store.decisions, decisionsBefore)
        XCTAssertEqual(store.approvedClusterIDs, approvedBefore)
    }

    @MainActor
    func testPauseReviewPreservesScanAndOnlyResumesForMatchingConfiguration() async throws {
        let keeper = PhotoCandidate(
            path: "/dest/keeper.jpg",
            size: 500,
            modificationTime: 0,
            qualityScore: 0.9
        )
        let duplicate = PhotoCandidate(
            path: "/dest/duplicate.jpg",
            size: 250,
            modificationTime: 0,
            qualityScore: 0.4
        )
        let cluster = DuplicateCluster(
            kind: .nearDuplicate,
            members: [keeper, duplicate],
            suggestedKeeperIDs: [keeper.path],
            bytesIfPruned: duplicate.size
        )
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [cluster]))
        let configuration = DeduplicateConfiguration(destinationPath: "/dest", timeWindowSeconds: 25)

        store.startScan(configuration: configuration)
        _ = await waitForCondition { store.status == .readyToReview }
        store.setDecision(.keep, forPath: duplicate.path)

        store.pauseReview()

        XCTAssertEqual(store.status, .idle)
        XCTAssertTrue(store.hasPausedReview)
        XCTAssertEqual(store.pausedReviewConfiguration, configuration)
        XCTAssertTrue(store.pausedReviewMatches(configuration: configuration))
        XCTAssertFalse(store.pausedReviewMatches(configuration: DeduplicateConfiguration(
            destinationPath: "/dest",
            timeWindowSeconds: 60
        )))
        XCTAssertEqual(store.clusters, [cluster])
        XCTAssertEqual(store.decisions.byPath[duplicate.path], .keep)

        store.resumePausedReview()

        XCTAssertEqual(store.status, .readyToReview)
        XCTAssertFalse(store.hasPausedReview)
        XCTAssertEqual(store.clusters, [cluster])
        XCTAssertEqual(store.decisions.byPath[duplicate.path], .keep)
    }

    @MainActor
    func testResetDiscardsPausedReview() async {
        let cluster = DuplicateCluster(
            kind: .nearDuplicate,
            members: [
                PhotoCandidate(path: "/dest/a.jpg", size: 100, modificationTime: 0, qualityScore: 0.9),
                PhotoCandidate(path: "/dest/b.jpg", size: 100, modificationTime: 0, qualityScore: 0.4),
            ],
            suggestedKeeperIDs: ["/dest/a.jpg"],
            bytesIfPruned: 100
        )
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [cluster]))

        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition { store.status == .readyToReview }
        store.pauseReview()

        XCTAssertTrue(store.hasPausedReview)

        store.reset()

        XCTAssertFalse(store.hasPausedReview)
        XCTAssertNil(store.pausedReviewConfiguration)
        XCTAssertTrue(store.clusters.isEmpty)
    }

    /// `commitReviewed` must use the scan-time configuration captured in
    /// `lastScanConfiguration`, even if Settings changed after review began,
    /// otherwise the previewed count/bytes can drift from the executor's final
    /// plan. The commit is scoped to reviewed clusters, so only the cluster the
    /// user approved reaches the executor.
    @MainActor
    func testCommitUsesScanConfigurationWhenSettingsChangeAfterReview() async throws {
        let heic = PhotoCandidate(
            path: "/dest/IMG.HEIC",
            size: 100,
            modificationTime: 0,
            isLivePhotoStill: true,
            pairedPath: "/dest/IMG.MOV"
        )
        let other = PhotoCandidate(
            path: "/dest/OTHER.HEIC",
            size: 50,
            modificationTime: 0,
            qualityScore: 0.9,
            isLivePhotoStill: true,
            pairedPath: "/dest/OTHER.MOV"
        )
        let cluster = DuplicateCluster(
            kind: .burst,
            members: [heic, other],
            suggestedKeeperIDs: ["/dest/OTHER.HEIC"],
            bytesIfPruned: 100
        )
        let engine = MockDeduplicateEngine(clusters: [cluster])
        let store = DeduplicateSessionStore(engine: engine)
        let scanConfiguration = DeduplicateConfiguration(
            destinationPath: "/dest",
            treatRawJpegPairsAsUnit: true,
            treatLivePhotoPairsAsUnit: true
        )

        store.startScan(configuration: scanConfiguration)
        _ = await waitForCondition { store.status == .readyToReview }

        // User reviews and approves the cluster; commit is scoped to it.
        store.acceptSuggestionsForCluster(cluster)
        let reviewedPlan = store.reviewedDeletionPlan()
        XCTAssertTrue(Set(reviewedPlan.pathsToDelete).contains("/dest/IMG.MOV"))

        let changedSettingsConfiguration = DeduplicateConfiguration(
            destinationPath: "/dest",
            treatRawJpegPairsAsUnit: true,
            treatLivePhotoPairsAsUnit: false
        )
        store.commitReviewed(configuration: changedSettingsConfiguration)

        XCTAssertEqual(engine.lastCommitConfiguration?.treatLivePhotoPairsAsUnit, true)
        XCTAssertEqual(engine.lastCommitConfiguration?.treatRawJpegPairsAsUnit, true)
        let commitPlan = try XCTUnwrap(engine.lastCommitPlan)
        XCTAssertEqual(Set(commitPlan.items.map(\.owningClusterID)), [cluster.id],
            "commitReviewed must scope the executor to reviewed clusters only")
        XCTAssertEqual(Set(commitPlan.pathsToDelete), Set(reviewedPlan.pathsToDelete))
    }

    /// Regression for review rec #3: `revert(receiptURL:)` previously
    /// reused `.committing` and landed in `.completed`, so the dedupe
    /// view briefly showed "Nothing to deduplicate" mid-revert and
    /// then "Removed N · reclaimed N MB" — wrong copy for an
    /// operation that restores trashed files. The new statuses
    /// `.reverting` and `.reverted` give the view a clean signal.
    @MainActor
    func testRevertEntersRevertingThenLandsInReverted() async {
        let engine = MockDeduplicateEngine(revertEvents: [
            .started(totalToDelete: 2),
            .itemTrashed(originalPath: "/dest/IMG.HEIC", trashURL: nil, sizeBytes: 100),
            .itemTrashed(originalPath: "/dest/IMG.MOV", trashURL: nil, sizeBytes: 200),
            .complete(DeduplicateCommitSummary(
                deletedCount: 2,
                failedCount: 0,
                bytesReclaimed: 300,
                receiptPath: nil,
                hardDelete: false
            )),
        ])
        let store = DeduplicateSessionStore(engine: engine)

        store.revert(receiptURL: URL(fileURLWithPath: "/tmp/receipt.json"), destinationRoot: "/dest")
        XCTAssertEqual(store.status, .reverting, "revert(...) must enter .reverting immediately, not .committing")

        let landed = await waitForCondition { store.status == .reverted }
        XCTAssertTrue(landed, "revert stream completion must land in .reverted")
        XCTAssertEqual(store.commitSummary?.deletedCount, 2)
    }

    /// Forward-commit regression: the new `isHandlingRevert` flag must
    /// reset cleanly so a commit that follows a revert still lands in
    /// `.completed` (not `.reverted`).
    @MainActor
    func testCommitStillLandsInCompletedAfterPriorRevert() async {
        let cluster = DuplicateCluster(
            kind: .burst,
            members: [
                PhotoCandidate(path: "/dest/a.jpg", size: 100, modificationTime: 0, qualityScore: 0.9),
                PhotoCandidate(path: "/dest/b.jpg", size: 100, modificationTime: 0, qualityScore: 0.4),
            ],
            suggestedKeeperIDs: ["/dest/a.jpg"],
            bytesIfPruned: 100
        )
        let engine = MockDeduplicateEngine(
            clusters: [cluster],
            commitEvents: [
                .started(totalToDelete: 1),
                .itemTrashed(originalPath: "/dest/b.jpg", trashURL: nil, sizeBytes: 100),
                .complete(DeduplicateCommitSummary(
                    deletedCount: 1, failedCount: 0, bytesReclaimed: 100,
                    receiptPath: nil, hardDelete: false
                )),
            ],
            revertEvents: [
                .started(totalToDelete: 0),
                .complete(DeduplicateCommitSummary(
                    deletedCount: 0, failedCount: 0, bytesReclaimed: 0,
                    receiptPath: nil, hardDelete: false
                )),
            ]
        )
        let store = DeduplicateSessionStore(engine: engine)

        // First a revert lands in .reverted, then a fresh scan + commit
        // must still reach .completed (not be sticky on revert).
        store.revert(receiptURL: URL(fileURLWithPath: "/tmp/r.json"), destinationRoot: "/dest")
        _ = await waitForCondition { store.status == .reverted }

        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition { store.status == .readyToReview }
        store.acceptSuggestionsForCluster(cluster)
        store.commitReviewed(configuration: DeduplicateConfiguration(destinationPath: "/dest"))

        XCTAssertEqual(store.status, .committing)
        let completed = await waitForCondition { store.status == .completed }
        XCTAssertTrue(completed, "Forward commit after a revert must land in .completed")
    }

    @MainActor
    func testCommitRecordsDeduplicateFolderHistory() async {
        let historyStore = UserDefaultsDeduplicateRunHistoryStore(defaults: defaults)
        let engine = MockDeduplicateEngine(
            commitEvents: [
                .started(totalToDelete: 2),
                .itemTrashed(originalPath: "/dest/a.jpg", trashURL: nil, sizeBytes: 100),
                .complete(DeduplicateCommitSummary(
                    deletedCount: 2,
                    failedCount: 1,
                    bytesReclaimed: 1_024,
                    receiptPath: "/dest/.organize_logs/dedupe_audit_receipt.json",
                    hardDelete: false
                )),
            ]
        )
        let store = DeduplicateSessionStore(engine: engine, runHistoryStore: historyStore)

        store.commitReviewed(configuration: DeduplicateConfiguration(destinationPath: "/Volumes/Dedupe"))
        _ = await waitForCondition { store.status == .completed }

        XCTAssertEqual(store.runHistory.count, 1)
        XCTAssertEqual(store.runHistory.first?.folderPath, "/Volumes/Dedupe")
        XCTAssertEqual(store.runHistory.first?.lastDeletedCount, 2)
        XCTAssertEqual(store.runHistory.first?.lastFailedCount, 1)
        XCTAssertEqual(store.runHistory.first?.lastBytesReclaimed, 1_024)
        XCTAssertEqual(store.runHistory.first?.runCount, 1)
        XCTAssertEqual(UserDefaultsDeduplicateRunHistoryStore(defaults: defaults).load(), store.runHistory)
    }

    // MARK: - keepAllInCluster / deleteAllInCluster

    /// keepAllInCluster must set every member to .keep, which removes all of
    /// them from the deletion plan (nothing to delete in a keep-everything cluster).
    @MainActor
    func testKeepAllInClusterSetsEveryMemberToKeepAndDropsThemFromDeletionPlan() async throws {
        let keeper = PhotoCandidate(path: "/dest/a.jpg", size: 100, modificationTime: 0, qualityScore: 0.9)
        let duplicate = PhotoCandidate(path: "/dest/b.jpg", size: 50, modificationTime: 0, qualityScore: 0.4)
        let cluster = DuplicateCluster(
            kind: .burst,
            members: [keeper, duplicate],
            suggestedKeeperIDs: [keeper.path],
            bytesIfPruned: 50,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .burst))
        )
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [cluster]))
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition { store.status == .readyToReview }

        // Auto-suggestion: keeper=.keep, duplicate=.delete → 1 file pending delete
        XCTAssertEqual(store.pendingDeleteCount, 1)

        store.keepAllInCluster(store.clusters[0])

        XCTAssertEqual(store.decisions.byPath[keeper.path], .keep)
        XCTAssertEqual(store.decisions.byPath[duplicate.path], .keep)
        XCTAssertEqual(store.pendingDeleteCount, 0, "Keeping all members must drop the cluster from the deletion plan")
    }

    @MainActor
    func testKeepAllUndoAndSwitchToAcceptRestoresProtectionKeptCount() async {
        let protectedCopy = PhotoCandidate(path: "/dest/Protected/a.jpg", size: 100, modificationTime: 0, qualityScore: 0.9)
        let protectedSecond = PhotoCandidate(path: "/dest/Protected/b.jpg", size: 100, modificationTime: 0, qualityScore: 0.8)
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [protectedCopy, protectedSecond],
            suggestedKeeperIDs: [protectedCopy.path],
            bytesIfPruned: 100
        )
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [cluster]))
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        store.undoManager = undoManager
        let rules = ResolvedDeduplicateFolderRules(
            protectedFolders: ["/dest/Protected"],
            preferredFolders: [],
            problems: []
        )
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"), folderRules: rules)
        _ = await waitForCondition { store.status == .readyToReview }

        undoManager.beginUndoGrouping()
        store.keepAllInCluster(store.clusters[0])
        undoManager.endUndoGrouping()
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 0)

        undoManager.undo()
        undoManager.beginUndoGrouping()
        store.acceptSuggestionsForCluster(store.clusters[0])
        undoManager.endUndoGrouping()
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 1, "Undoing Keep All and accepting suggestions must count the protected file again")

        undoManager.beginUndoGrouping()
        store.keepAllInCluster(store.clusters[0])
        undoManager.endUndoGrouping()
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 0)

        undoManager.beginUndoGrouping()
        store.acceptSuggestionsForCluster(store.clusters[0])
        undoManager.endUndoGrouping()
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 1, "Switching from Keep All to Accept Suggestion must clear keptWholeClusterIDs")
    }

    @MainActor
    func testRevertErrorStillNotifiesOnRevertFinished() async {
        let engine = NativeDeduplicateEngine(authorizer: UnrestrictedTrialAuthorizer())
        let store = DeduplicateSessionStore(engine: engine)
        var finished = false
        store.onRevertFinished = { finished = true }

        let missingRoot = "/tmp/nonexistent-revert-root-\(UUID().uuidString)"
        store.revert(
            receiptURL: URL(fileURLWithPath: missingRoot).appendingPathComponent(".organize_logs/r.json"),
            destinationRoot: missingRoot
        )

        XCTAssertTrue(finished, "onRevertFinished must fire even when engine.revert throws")
    }

    /// deleteAllInCluster writes .delete for every member, including the suggested
    /// keeper. The planner's per-cluster safety rail then skips execution when all
    /// members are .delete (preventing total loss), so pendingDeleteCount stays 0.
    /// The test pins both invariants: decisions are stored correctly AND the planner
    /// won't blindly wipe a whole cluster.
    @MainActor
    func testDeleteAllInClusterSetsEveryMemberToDeleteAndSafetyRailPreventsExecution() async throws {
        let keeper = PhotoCandidate(path: "/dest/a.jpg", size: 100, modificationTime: 0, qualityScore: 0.9)
        let duplicate = PhotoCandidate(path: "/dest/b.jpg", size: 50, modificationTime: 0, qualityScore: 0.4)
        let cluster = DuplicateCluster(
            kind: .burst,
            members: [keeper, duplicate],
            suggestedKeeperIDs: [keeper.path],
            bytesIfPruned: 50
        )
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [cluster]))
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition { store.status == .readyToReview }

        store.deleteAllInCluster(store.clusters[0])

        // Decisions are stored correctly
        XCTAssertEqual(store.decisions.byPath[keeper.path], .delete)
        XCTAssertEqual(store.decisions.byPath[duplicate.path], .delete)
        // Planner safety rail: a cluster where every member is .delete is skipped
        // entirely to prevent accidentally destroying all copies of a photo.
        XCTAssertEqual(store.pendingDeleteCount, 0,
            "Safety rail must skip a cluster where all members are marked delete")
    }

    // MARK: - Edited variants (edit preservation WP-08, INV-31)

    private func editedVariantStoreCluster() -> (cluster: DuplicateCluster, variantPath: String) {
        let keeper = PhotoCandidate(path: "/dest/other.jpg", size: 100, modificationTime: 0, qualityScore: 0.9)
        let original = PhotoCandidate(path: "/dest/x.jpg", size: 50, modificationTime: 0, qualityScore: 0.4)
        var variant = PhotoCandidate(path: "/dest/x-edited.jpg", size: 50, modificationTime: 0, qualityScore: 0.3)
        variant.isProtectedEditedVariant = true
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [keeper, original, variant],
            suggestedKeeperIDs: [keeper.path],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
        )
        return (cluster, variant.path)
    }

    // AGENTS-INVARIANT: 31
    @MainActor
    func testDeleteAllInClusterLeavesProtectedVariant() async throws {
        let fixture = editedVariantStoreCluster()
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [fixture.cluster]))
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition { store.status == .readyToReview }

        store.deleteAllInCluster(store.clusters[0])

        XCTAssertEqual(store.decisions.byPath["/dest/x.jpg"], .delete)
        XCTAssertEqual(store.decisions.byPath["/dest/other.jpg"], .delete)
        XCTAssertEqual(store.decisions.byPath[fixture.variantPath], .keep)
        XCTAssertFalse(store.currentDeletionPlan().pathsToDelete.contains(fixture.variantPath))
    }

    // AGENTS-INVARIANT: 31
    @MainActor
    func testReviewSuggestionsShowProtectedVariantAsKeep() async throws {
        let fixture = editedVariantStoreCluster()
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [fixture.cluster]))
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition { store.status == .readyToReview }

        // What the review shows with no explicit decision: the variant is Keep
        // even though the high-confidence cluster auto-selects its other members.
        let keepers = DedupeDecisions().keepersForCluster(store.clusters[0])
        XCTAssertTrue(keepers.contains(fixture.variantPath))
        XCTAssertTrue(keepers.contains("/dest/other.jpg"))
        XCTAssertFalse(keepers.contains("/dest/x.jpg"))

        // Accepting the suggestion stores Keep for it, and the plan agrees.
        store.acceptSuggestionsForCluster(store.clusters[0])
        XCTAssertEqual(store.decisions.byPath[fixture.variantPath], .keep)
        XCTAssertEqual(store.decisions.byPath["/dest/x.jpg"], .delete)
        XCTAssertEqual(store.currentDeletionPlan().pathsToDelete, ["/dest/x.jpg"])
    }

    // Review-pane fallback (BLOCKED B-3): with no explicit decision the panes
    // must show what the planner will do, never "Suggested for removal" for a
    // protected edited variant.
    // AGENTS-INVARIANT: 31
    @MainActor
    func testEffectiveDecisionForProtectedVariantWithNoExplicitDecisionIsKeep() async throws {
        let fixture = editedVariantStoreCluster()
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [fixture.cluster]))
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition { store.status == .readyToReview }
        let cluster = store.clusters[0]
        let byPath = Dictionary(uniqueKeysWithValues: cluster.members.map { ($0.path, $0) })

        // Reset the review: no explicit decisions at all.
        store.decisions = DedupeDecisions()

        XCTAssertEqual(store.decisions.effectiveDecision(for: byPath[fixture.variantPath]!, in: cluster), .keep)
        XCTAssertEqual(store.decisions.effectiveDecision(for: byPath["/dest/x.jpg"]!, in: cluster), .delete)
        XCTAssertEqual(store.decisions.effectiveDecision(for: byPath["/dest/other.jpg"]!, in: cluster), .keep)

        // The screen and the plan agree: only the file shown as Delete is trashed.
        XCTAssertEqual(store.currentDeletionPlan().pathsToDelete, ["/dest/x.jpg"])

        // An explicit decision always wins over the fallback.
        store.setDecision(.delete, forPath: fixture.variantPath)
        XCTAssertEqual(store.decisions.effectiveDecision(for: byPath[fixture.variantPath]!, in: cluster), .delete)
    }

    // AGENTS-INVARIANT: 31
    @MainActor
    func testEffectiveDecisionInReviewOnlyClusterMatchesPlannerKeep() async throws {
        // A cluster the planner will not auto-select (medium confidence): with
        // no explicit decision every member is kept, so none may read Delete.
        let keeper = PhotoCandidate(path: "/dest/a.jpg", size: 100, modificationTime: 0, qualityScore: 0.9)
        let other = PhotoCandidate(path: "/dest/b.jpg", size: 50, modificationTime: 0, qualityScore: 0.4)
        let cluster = DuplicateCluster(
            kind: .nearDuplicate,
            members: [keeper, other],
            suggestedKeeperIDs: [keeper.path],
            bytesIfPruned: 50,
            annotation: ClusterAnnotation(confidence: .medium, matchReason: MatchReason(kind: .exactDuplicate))
        )
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [cluster]))
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition { store.status == .readyToReview }
        store.decisions = DedupeDecisions()

        XCTAssertEqual(store.decisions.effectiveDecision(for: keeper, in: cluster), .keep)
        XCTAssertEqual(store.decisions.effectiveDecision(for: other, in: cluster), .keep)
        XCTAssertEqual(store.currentDeletionPlan().count, 0)
    }

    // AGENTS-INVARIANT: 31
    @MainActor
    func testSuggestedDecisionForTriageKeepsProtectedVariant() async throws {
        let fixture = editedVariantStoreCluster()
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [fixture.cluster]))
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition { store.status == .readyToReview }
        let cluster = store.clusters[0]
        let byPath = Dictionary(uniqueKeysWithValues: cluster.members.map { ($0.path, $0) })

        // What Quick Review shows must be what Accept stores.
        XCTAssertEqual(store.suggestedDecision(for: byPath[fixture.variantPath]!, in: cluster), .keep)
        XCTAssertEqual(store.suggestedDecision(for: byPath["/dest/x.jpg"]!, in: cluster), .delete)
        XCTAssertEqual(store.suggestedDecision(for: byPath["/dest/other.jpg"]!, in: cluster), .keep)
        store.acceptSuggestionsForCluster(cluster)
        for member in cluster.members {
            XCTAssertEqual(store.decisions.byPath[member.path], store.suggestedDecision(for: member, in: cluster))
        }
    }

    // MARK: - reviewedClusters / reviewedDeletionPlan / commitReviewed

    /// A cluster is reviewed when every member has an explicit decision in
    /// decisions.byPath. Clusters with any undecided member are excluded.
    @MainActor
    func testReviewedClustersExcludesClustersMissingExplicitDecisions() async throws {
        let clusterA = DuplicateCluster(
            kind: .burst,
            members: [
                PhotoCandidate(path: "/dest/a1.jpg", size: 100, modificationTime: 0, qualityScore: 0.9),
                PhotoCandidate(path: "/dest/a2.jpg", size: 50, modificationTime: 0, qualityScore: 0.4),
            ],
            suggestedKeeperIDs: ["/dest/a1.jpg"],
            bytesIfPruned: 50
        )
        let clusterB = DuplicateCluster(
            kind: .nearDuplicate,
            members: [
                PhotoCandidate(path: "/dest/b1.jpg", size: 200, modificationTime: 0, qualityScore: 0.8),
                PhotoCandidate(path: "/dest/b2.jpg", size: 100, modificationTime: 0, qualityScore: 0.3),
            ],
            suggestedKeeperIDs: ["/dest/b1.jpg"],
            bytesIfPruned: 100
        )
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [clusterA, clusterB]))
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition { store.status == .readyToReview }

        // Clear all auto-populated decisions so neither cluster is "reviewed"
        store.decisions = DedupeDecisions(byPath: [:])
        XCTAssertTrue(store.reviewedClusters.isEmpty, "No explicit decisions → no reviewed clusters")

        // Explicitly decide all of clusterA
        store.keepAllInCluster(store.clusters[0])
        XCTAssertEqual(store.reviewedClusters.map(\.id), [clusterA.id], "Only fully decided cluster should be reviewed")
        XCTAssertFalse(store.reviewedClusters.map(\.id).contains(clusterB.id))

        // Explicitly decide all of clusterB
        store.acceptSuggestionsForCluster(store.clusters[1])
        XCTAssertEqual(store.reviewedClusters.count, 2, "Both clusters reviewed after all decisions set")
    }

    /// reviewedDeletionPlan returns a plan scoped to reviewed clusters only.
    /// Deletes in unreviewed clusters must not appear in the plan.
    @MainActor
    func testReviewedDeletionPlanScopedToReviewedClustersOnly() async throws {
        let clusterA = DuplicateCluster(
            kind: .burst,
            members: [
                PhotoCandidate(path: "/dest/a1.jpg", size: 100, modificationTime: 0, qualityScore: 0.9),
                PhotoCandidate(path: "/dest/a2.jpg", size: 50, modificationTime: 0, qualityScore: 0.4),
            ],
            suggestedKeeperIDs: ["/dest/a1.jpg"],
            bytesIfPruned: 50
        )
        let clusterB = DuplicateCluster(
            kind: .nearDuplicate,
            members: [
                PhotoCandidate(path: "/dest/b1.jpg", size: 200, modificationTime: 0, qualityScore: 0.8),
                PhotoCandidate(path: "/dest/b2.jpg", size: 100, modificationTime: 0, qualityScore: 0.3),
            ],
            suggestedKeeperIDs: ["/dest/b1.jpg"],
            bytesIfPruned: 100
        )
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [clusterA, clusterB]))
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition { store.status == .readyToReview }

        // Clear decisions, then only decide clusterA (keep a1, delete a2)
        store.decisions = DedupeDecisions(byPath: [:])
        store.acceptSuggestionsForCluster(store.clusters[0])

        let plan = store.reviewedDeletionPlan()
        let paths = Set(plan.pathsToDelete)

        XCTAssertTrue(paths.contains("/dest/a2.jpg"), "Reviewed cluster's delete must be in the plan")
        XCTAssertFalse(paths.contains("/dest/b1.jpg"), "Unreviewed cluster must not appear in the plan")
        XCTAssertFalse(paths.contains("/dest/b2.jpg"), "Unreviewed cluster must not appear in the plan")
    }

    /// commitReviewed must pass only the reviewed clusters to the engine,
    /// leaving unreviewed clusters untouched.
    @MainActor
    func testCommitReviewedPassesOnlyReviewedClustersToEngine() async throws {
        let clusterA = DuplicateCluster(
            kind: .burst,
            members: [
                PhotoCandidate(path: "/dest/a1.jpg", size: 100, modificationTime: 0, qualityScore: 0.9),
                PhotoCandidate(path: "/dest/a2.jpg", size: 50, modificationTime: 0, qualityScore: 0.4),
            ],
            suggestedKeeperIDs: ["/dest/a1.jpg"],
            bytesIfPruned: 50
        )
        let clusterB = DuplicateCluster(
            kind: .nearDuplicate,
            members: [
                PhotoCandidate(path: "/dest/b1.jpg", size: 200, modificationTime: 0, qualityScore: 0.8),
                PhotoCandidate(path: "/dest/b2.jpg", size: 100, modificationTime: 0, qualityScore: 0.3),
            ],
            suggestedKeeperIDs: ["/dest/b1.jpg"],
            bytesIfPruned: 100
        )
        let engine = MockDeduplicateEngine(clusters: [clusterA, clusterB])
        let store = DeduplicateSessionStore(engine: engine)
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition { store.status == .readyToReview }

        // Clear decisions, then only review clusterA
        store.decisions = DedupeDecisions(byPath: [:])
        store.acceptSuggestionsForCluster(store.clusters[0])

        store.commitReviewed(configuration: DeduplicateConfiguration(destinationPath: "/dest"))

        let committedClusterIDs = Set(engine.lastCommitPlan?.items.map(\.owningClusterID) ?? [])
        XCTAssertEqual(committedClusterIDs, [clusterA.id],
            "commitReviewed must pass only the reviewed cluster to the engine")
        XCTAssertFalse(committedClusterIDs.contains(clusterB.id),
            "Unreviewed cluster must not be passed to the engine")
    }

    /// Regression: "Accept & Next" must not revert user decisions to the app suggestion.
    /// The button now only advances; it no longer calls acceptSuggestionsForCluster.
    /// This test verifies that a user override (setDecision) survives without any
    /// acceptSuggestionsForCluster call — mirroring what the fixed button action does.
    @MainActor
    func testUserDecisionPreservedWithoutAcceptSuggestions() async throws {
        let cluster = DuplicateCluster(
            kind: .burst,
            members: [
                PhotoCandidate(path: "/dest/a1.jpg", size: 100, modificationTime: 0, qualityScore: 0.9),
                PhotoCandidate(path: "/dest/a2.jpg", size: 50, modificationTime: 0, qualityScore: 0.4),
            ],
            suggestedKeeperIDs: ["/dest/a1.jpg"],
            bytesIfPruned: 50,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .burst))
        )
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [cluster]))
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition { store.status == .readyToReview }

        // Scan completion pre-populates: a1 → keep, a2 → delete (the suggestion).
        XCTAssertEqual(store.decisions.byPath["/dest/a1.jpg"], .keep)
        XCTAssertEqual(store.decisions.byPath["/dest/a2.jpg"], .delete)

        // User flips the suggested keeper to delete (a manual override).
        store.setDecision(.delete, forPath: "/dest/a1.jpg")
        store.setDecision(.keep, forPath: "/dest/a2.jpg")

        // "Accept & Next" now only advances — it does NOT call acceptSuggestionsForCluster.
        // Assert the user's decisions survive unchanged.
        XCTAssertEqual(store.decisions.byPath["/dest/a1.jpg"], .delete,
            "User override must not be reverted by Accept & Next")
        XCTAssertEqual(store.decisions.byPath["/dest/a2.jpg"], .keep,
            "User override must not be reverted by Accept & Next")
    }

    @MainActor
    func testDeduplicateFolderHistoryAggregatesAndMovesRecentFolderFirst() {
        let historyStore = UserDefaultsDeduplicateRunHistoryStore(defaults: defaults, limit: 3)
        let firstSummary = DeduplicateCommitSummary(
            deletedCount: 2,
            failedCount: 0,
            bytesReclaimed: 2_000,
            receiptPath: "/a/receipt-1.json",
            hardDelete: false
        )
        let secondSummary = DeduplicateCommitSummary(
            deletedCount: 3,
            failedCount: 1,
            bytesReclaimed: 3_000,
            receiptPath: "/b/receipt.json",
            hardDelete: true
        )
        let thirdSummary = DeduplicateCommitSummary(
            deletedCount: 4,
            failedCount: 0,
            bytesReclaimed: 4_000,
            receiptPath: "/a/receipt-2.json",
            hardDelete: false
        )

        _ = historyStore.recordRun(
            destinationPath: " /Volumes/A ",
            summary: firstSummary,
            completedAt: Date(timeIntervalSince1970: 1)
        )
        _ = historyStore.recordRun(
            destinationPath: "/Volumes/B",
            summary: secondSummary,
            completedAt: Date(timeIntervalSince1970: 2)
        )
        let records = historyStore.recordRun(
            destinationPath: "/Volumes/A",
            summary: thirdSummary,
            completedAt: Date(timeIntervalSince1970: 3)
        )

        XCTAssertEqual(records.map(\.folderPath), ["/Volumes/A", "/Volumes/B"])
        XCTAssertEqual(records.first?.runCount, 2)
        XCTAssertEqual(records.first?.lastDeletedCount, 4)
        XCTAssertEqual(records.first?.totalDeletedCount, 6)
        XCTAssertEqual(records.first?.totalBytesReclaimed, 6_000)
        XCTAssertEqual(records.first?.lastReceiptPath, "/a/receipt-2.json")
        XCTAssertEqual(records[1].lastHardDelete, true)
    }

    @MainActor
    func testUndoRedoStateRestoration() async throws {
        let clusterID = UUID()
        let file1 = PhotoCandidate(path: "/dest/file1.jpg", size: 100, modificationTime: 0)
        let file2 = PhotoCandidate(path: "/dest/file2.jpg", size: 100, modificationTime: 0)
        let cluster = DuplicateCluster(
            id: clusterID,
            kind: .burst,
            members: [file1, file2],
            suggestedKeeperIDs: [file1.path],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .burst))
        )
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [cluster]))
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition {
            if case .readyToReview = store.status {
                return true
            }
            return false
        }

        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        store.undoManager = undoManager

        // Initial state from suggestions: keep file1, delete file2
        XCTAssertEqual(store.decisions.byPath[file1.path], DedupeDecision.keep)
        XCTAssertEqual(store.decisions.byPath[file2.path], DedupeDecision.delete)
        XCTAssertFalse(store.approvedClusterIDs.contains(clusterID))

        // Action 1: set decision for file2 to keep
        undoManager.beginUndoGrouping()
        store.setDecision(DedupeDecision.keep, forPath: file2.path)
        undoManager.endUndoGrouping()
        XCTAssertEqual(store.decisions.byPath[file2.path], DedupeDecision.keep)
        XCTAssertTrue(store.approvedClusterIDs.contains(clusterID))

        // Undo Action 1
        XCTAssertTrue(undoManager.canUndo)
        undoManager.undo()
        XCTAssertEqual(store.decisions.byPath[file2.path], DedupeDecision.delete)
        XCTAssertFalse(store.approvedClusterIDs.contains(clusterID))

        // Redo Action 1
        XCTAssertTrue(undoManager.canRedo)
        undoManager.redo()
        XCTAssertEqual(store.decisions.byPath[file2.path], DedupeDecision.keep)
        XCTAssertTrue(store.approvedClusterIDs.contains(clusterID))

        // Action 2: keepAllInCluster
        undoManager.beginUndoGrouping()
        store.keepAllInCluster(cluster)
        undoManager.endUndoGrouping()
        XCTAssertEqual(store.decisions.byPath[file1.path], DedupeDecision.keep)
        XCTAssertEqual(store.decisions.byPath[file2.path], DedupeDecision.keep)

        // Action 3: deleteAllInCluster
        undoManager.beginUndoGrouping()
        store.deleteAllInCluster(cluster)
        undoManager.endUndoGrouping()
        XCTAssertEqual(store.decisions.byPath[file1.path], DedupeDecision.delete)
        XCTAssertEqual(store.decisions.byPath[file2.path], DedupeDecision.delete)

        // Undo Action 3 (restores to keep all)
        undoManager.undo()
        XCTAssertEqual(store.decisions.byPath[file1.path], DedupeDecision.keep)
        XCTAssertEqual(store.decisions.byPath[file2.path], DedupeDecision.keep)

        // Undo Action 2 (restores to Action 1 state)
        undoManager.undo()
        XCTAssertEqual(store.decisions.byPath[file2.path], DedupeDecision.keep)

        // Undo Action 1 (restores to initial suggestion state)
        undoManager.undo()
        XCTAssertEqual(store.decisions.byPath[file2.path], DedupeDecision.delete)
        XCTAssertFalse(store.approvedClusterIDs.contains(clusterID))
    }

    // MARK: - Review lanes, accept by lane and the free batch (FRX WP-12)

    private func laneCluster(
        _ name: String,
        lane: DeduplicateReviewLane,
        deletes: Int = 1,
        size: Int64 = 100
    ) -> DuplicateCluster {
        var members = [PhotoCandidate(path: "/dest/\(name)/keep.jpg", size: size, modificationTime: 0)]
        for index in 1...deletes {
            members.append(PhotoCandidate(path: "/dest/\(name)/d\(index).jpg", size: size, modificationTime: 0))
        }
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
            bytesIfPruned: Int64(deletes) * size,
            annotation: ClusterAnnotation(confidence: confidence, matchReason: MatchReason(kind: kind))
        )
    }

    /// Members of an exact group share one identity; everything else is unique by path.
    private func laneSnapshot(
        _ clusters: [DuplicateCluster],
        overriding: [String: FileIdentity] = [:]
    ) -> DeduplicateScanSnapshot {
        var identities: [String: FileIdentity] = [:]
        for cluster in clusters {
            for member in cluster.members {
                let digest = cluster.kind == .exactDuplicate ? "exact-\(cluster.id.uuidString)" : "path-\(member.path)"
                identities[member.path] = FileIdentity(size: member.size, digest: digest)
            }
        }
        identities.merge(overriding) { _, explicit in explicit }
        return DeduplicateScanSnapshot(identitiesByPath: identities)
    }

    @MainActor
    private func laneEngine(
        _ clusters: [DuplicateCluster],
        commitEvents: [DeduplicateCommitEvent] = []
    ) -> MockDeduplicateEngine {
        MockDeduplicateEngine(
            clusters: clusters,
            summary: DeduplicateSummary(scanSnapshot: laneSnapshot(clusters)),
            commitEvents: commitEvents
        )
    }

    @MainActor
    private func laneStore(
        engine: MockDeduplicateEngine,
        snapshotStore: InMemoryDeduplicateReviewSnapshotStore = InMemoryDeduplicateReviewSnapshotStore()
    ) -> DeduplicateSessionStore {
        let suiteName = temporaryDefaultsSuiteName("DeduplicateSessionStoreTests")
        let isolatedDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        isolatedDefaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { isolatedDefaults.removePersistentDomain(forName: suiteName) }
        return DeduplicateSessionStore(
            engine: engine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: isolatedDefaults),
            reviewSnapshotStore: snapshotStore,
            saveDebounceNanoseconds: 60_000_000_000
        )
    }

    @MainActor
    private func scannedLaneStore(
        _ clusters: [DuplicateCluster],
        commitEvents: [DeduplicateCommitEvent] = [],
        snapshotStore: InMemoryDeduplicateReviewSnapshotStore = InMemoryDeduplicateReviewSnapshotStore()
    ) async -> (store: DeduplicateSessionStore, engine: MockDeduplicateEngine) {
        let engine = laneEngine(clusters, commitEvents: commitEvents)
        let store = laneStore(engine: engine, snapshotStore: snapshotStore)
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        return (store, engine)
    }

    @MainActor
    private func pumpRunLoop(timeout: TimeInterval = 3, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    // MARK: - Review-only groups start with every photo on Keep (INV-06)

    // AGENTS-INVARIANT: 6
    @MainActor
    func testReviewOnlyGroupStartsWithEveryPhotoOnKeep() async {
        let weak = laneCluster("weak", lane: .lookAtEach, deletes: 2)
        let same = laneCluster("same", lane: .identical)
        let near = laneCluster("near", lane: .nearlyIdentical)
        let (store, _) = await scannedLaneStore([weak, same, near])

        XCTAssertEqual(weak.members.map { store.decisions.byPath[$0.path] }, [.keep, .keep, .keep])
        XCTAssertEqual(store.decisions.byPath["/dest/same/d1.jpg"], .delete, "safe groups keep their suggestion")
        XCTAssertEqual(store.decisions.byPath["/dest/near/d1.jpg"], .delete, "safe groups keep their suggestion")
        XCTAssertFalse(store.currentDeletionPlan().items.contains { $0.path.hasPrefix("/dest/weak/") })
    }

    // AGENTS-INVARIANT: 6
    @MainActor
    func testChangingOnePhotoInAReviewOnlyGroupNeverSelectsAnother() async {
        let weak = laneCluster("weak", lane: .lookAtEach, deletes: 2)
        let (store, _) = await scannedLaneStore([weak])

        store.setDecision(.keep, forPath: "/dest/weak/d1.jpg", inCluster: weak.id)
        XCTAssertEqual(store.reviewedDeletionPlan().items.map(\.path), [])

        store.setDecision(.delete, forPath: "/dest/weak/d1.jpg", inCluster: weak.id)
        XCTAssertEqual(store.reviewedDeletionPlan().items.map(\.path), ["/dest/weak/d1.jpg"])
    }

    // AGENTS-INVARIANT: 6
    @MainActor
    func testApprovingAnUntouchedReviewOnlyGroupRemovesNothing() async {
        let weak = laneCluster("weak", lane: .lookAtEach, deletes: 2)
        let (store, _) = await scannedLaneStore([weak])

        store.approveCluster(weak.id)

        XCTAssertTrue(store.approvedClusterIDs.contains(weak.id))
        XCTAssertEqual(store.reviewedDeletionPlan().items.map(\.path), [])
    }

    /// Quick Review shows the suggestion and Accept applies it, so this is an explicit choice.
    @MainActor
    func testAcceptingTheSuggestionOfAReviewOnlyGroupStillSelectsItsExtraPhotos() async {
        let weak = laneCluster("weak", lane: .lookAtEach, deletes: 2)
        let (store, _) = await scannedLaneStore([weak])
        XCTAssertEqual(store.suggestedDecision(for: weak.members[1], in: weak), .delete)

        store.acceptSuggestionsForCluster(weak)

        XCTAssertEqual(store.reviewedDeletionPlan().items.map(\.path), ["/dest/weak/d1.jpg", "/dest/weak/d2.jpg"])
    }

    /// A photo in a safe group and a review-only group starts on Keep, so editing the
    /// review-only group can't select it; accepting the safe group still does.
    // AGENTS-INVARIANT: 6
    @MainActor
    func testPhotoSharedWithAReviewOnlyGroupStartsOnKeep() async {
        let shared = PhotoCandidate(path: "/dest/shared.jpg", size: 100, modificationTime: 0)
        let safeKeeper = PhotoCandidate(path: "/dest/safe.jpg", size: 100, modificationTime: 0)
        let other = PhotoCandidate(path: "/dest/other.jpg", size: 100, modificationTime: 0)
        let safe = DuplicateCluster(
            kind: .exactDuplicate, members: [safeKeeper, shared], suggestedKeeperIDs: [safeKeeper.id], bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate)))
        let weak = DuplicateCluster(
            kind: .nearDuplicate, members: [shared, other], suggestedKeeperIDs: [shared.id], bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .medium, matchReason: MatchReason(kind: .nearDuplicate)))
        let weakSuggestingDelete = DuplicateCluster(
            kind: .nearDuplicate, members: [other, shared], suggestedKeeperIDs: [other.id], bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .medium, matchReason: MatchReason(kind: .nearDuplicate)))

        for review in [weak, weakSuggestingDelete] {
            let (store, _) = await scannedLaneStore([safe, review])
            XCTAssertEqual(store.decisions.byPath[shared.path], .keep)
            store.setDecision(.keep, forPath: other.path, inCluster: review.id)
            XCTAssertEqual(store.reviewedDeletionPlan().items.map(\.path), [])
        }

        let (store, _) = await scannedLaneStore([safe, weakSuggestingDelete])
        store.acceptSuggestionsForCluster(safe)
        XCTAssertEqual(store.reviewedDeletionPlan().items.map(\.path), [shared.path])
    }

    @MainActor
    func testLaneSummariesCountUnreviewedGroupsFilesAndBytes() async throws {
        let sameA = laneCluster("sameA", lane: .identical, deletes: 2)
        let sameB = laneCluster("sameB", lane: .identical, deletes: 1)
        let nearly = laneCluster("nearly", lane: .nearlyIdentical, deletes: 1)
        let look = laneCluster("look", lane: .lookAtEach, deletes: 3)
        let (store, _) = await scannedLaneStore([sameA, sameB, nearly, look])

        XCTAssertEqual(store.lane(for: sameA), .identical)
        XCTAssertEqual(store.lane(for: nearly), .nearlyIdentical)
        XCTAssertEqual(store.lane(for: look), .lookAtEach)
        XCTAssertEqual(store.laneSummaries[.identical], DeduplicateLaneSummary(groups: 2, files: 3, bytes: 300))
        XCTAssertEqual(store.laneSummaries[.nearlyIdentical], DeduplicateLaneSummary(groups: 1, files: 1, bytes: 100))
        XCTAssertEqual(store.laneSummaries[.lookAtEach], DeduplicateLaneSummary(groups: 1, files: 3, bytes: 300))

        // A reviewed group no longer counts as waiting.
        store.approveCluster(sameA.id)
        XCTAssertEqual(store.laneSummaries[.identical], DeduplicateLaneSummary(groups: 1, files: 1, bytes: 100))
        XCTAssertEqual(store.laneSummaries[.lookAtEach], DeduplicateLaneSummary(groups: 1, files: 3, bytes: 300))
    }

    /// Two folders each hold X.jpg and X.dng. The JPEG group is exact (keeper a/X.jpg); the DNG
    /// group is nearly identical (suggested keeper b/X.dng). The JPEGs pair with the DNGs.
    private func jpegAndDngGroups() -> (jpegs: DuplicateCluster, dngs: DuplicateCluster) {
        func candidate(_ path: String, isRaw: Bool, paired: String) -> PhotoCandidate {
            PhotoCandidate(path: path, size: 100, modificationTime: 0, isRaw: isRaw, pairedPath: paired)
        }
        let jpegMembers = [
            candidate("/dest/a/X.jpg", isRaw: false, paired: "/dest/a/X.dng"),
            candidate("/dest/b/X.jpg", isRaw: false, paired: "/dest/b/X.dng"),
        ]
        let dngMembers = [
            candidate("/dest/b/X.dng", isRaw: true, paired: "/dest/b/X.jpg"),
            candidate("/dest/a/X.dng", isRaw: true, paired: "/dest/a/X.jpg"),
        ]
        func group(_ members: [PhotoCandidate], kind: ClusterKind) -> DuplicateCluster {
            DuplicateCluster(
                kind: kind,
                members: members,
                suggestedKeeperIDs: [members[0].id],
                bytesIfPruned: 100,
                annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: kind))
            )
        }
        return (group(jpegMembers, kind: .exactDuplicate), group(dngMembers, kind: .nearDuplicate))
    }

    /// Pair fan-out from a reviewed group must not trash a file that an unreviewed group
    /// still shows as its keeper. The reviewed plan, the frozen commit plan and the free
    /// batch all take the same protection.
    @MainActor
    // AGENTS-INVARIANT: 14
    func testReviewedPlanNeverFansOutIntoAnUnreviewedGroup() async throws {
        let (jpegs, dngs) = jpegAndDngGroups()
        let other = laneCluster("other", lane: .lookAtEach, deletes: 2)
        let (store, engine) = await scannedLaneStore([jpegs, dngs, other])
        store.setDecision(.keep, forPath: "/dest/a/X.jpg")
        store.setDecision(.delete, forPath: "/dest/b/X.jpg")
        store.setDecision(.delete, forPath: "/dest/other/d1.jpg")
        store.setDecision(.delete, forPath: "/dest/other/d2.jpg")
        XCTAssertEqual(store.approvedClusterIDs, [jpegs.id, other.id], "premise: the DNG group is unreviewed")

        let expected: Set<String> = ["/dest/b/X.jpg", "/dest/other/d1.jpg", "/dest/other/d2.jpg"]
        XCTAssertEqual(Set(store.reviewedDeletionPlan().items.map(\.path)), expected)
        let frozen = store.prepareReviewedCommitPlan()
        XCTAssertEqual(Set(frozen.items.map(\.path)), expected)
        XCTAssertEqual(store.preparedCommitPlan, frozen, "the plan shown is the plan frozen")

        // The free batch (allowance 2) is a slice of that same plan and never includes the keeper.
        let offer = try XCTUnwrap(store.freeBatchOffer(remaining: 2))
        XCTAssertEqual(offer.plan.items.map(\.path), ["/dest/b/X.jpg"])

        store.commitReviewed(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let committed = await waitForCondition { engine.lastCommitPlan != nil }
        XCTAssertTrue(committed)
        XCTAssertEqual(Set(engine.lastCommitPlan?.items.map(\.path) ?? []), expected)

        // INV-14: a DNG outside the passed groups is unique content, so even an unprotected
        // plan no longer carries it along with its JPEG.
        let unprotected = DeduplicationPlanner.plan(
            decisions: store.decisions,
            clusters: [jpegs, other],
            configuration: DeduplicateConfiguration(destinationPath: "/dest"),
            snapshot: engine.summary.scanSnapshot
        )
        XCTAssertFalse(unprotected.items.contains { $0.path == "/dest/b/X.dng" })
    }

    /// The count a lane card shows is what accepting the lane would plan, so it holds back
    /// files that belong to the other, still unreviewed lanes.
    @MainActor
    // AGENTS-INVARIANT: 14
    func testLaneSummaryHoldsBackFilesOfOtherUnreviewedLanes() async throws {
        let (jpegs, dngs) = jpegAndDngGroups()
        let (store, _) = await scannedLaneStore([jpegs, dngs])
        XCTAssertEqual(store.lane(for: jpegs), .identical)
        XCTAssertEqual(store.lane(for: dngs), .nearlyIdentical)

        // Accepting the JPEG lane removes b/X.jpg only; b/X.dng is the DNG group's keeper.
        XCTAssertEqual(store.laneSummaries[.identical], DeduplicateLaneSummary(groups: 1, files: 1, bytes: 100))
        // Accepting the DNG lane removes a/X.dng only; a/X.jpg is the JPEG group's keeper.
        XCTAssertEqual(store.laneSummaries[.nearlyIdentical], DeduplicateLaneSummary(groups: 1, files: 1, bytes: 100))
    }

    @MainActor
    func testLaneSummariesUpdateAfterAccept() async throws {
        let same = laneCluster("same", lane: .identical, deletes: 2)
        let nearly = laneCluster("nearly", lane: .nearlyIdentical, deletes: 1)
        let (store, _) = await scannedLaneStore([same, nearly])
        XCTAssertEqual(store.laneSummaries[.identical]?.groups, 1)

        store.acceptSuggestions(in: .identical)

        XCTAssertEqual(store.laneSummaries[.identical], DeduplicateLaneSummary(groups: 0, files: 0, bytes: 0))
        XCTAssertEqual(store.laneSummaries[.nearlyIdentical], DeduplicateLaneSummary(groups: 1, files: 1, bytes: 100))
    }

    @MainActor
    // AGENTS-INVARIANT: 6
    func testAcceptIdenticalApprovesOnlyIdenticalGroups() async throws {
        let same = laneCluster("same", lane: .identical, deletes: 2)
        let nearly = laneCluster("nearly", lane: .nearlyIdentical, deletes: 1)
        let look = laneCluster("look", lane: .lookAtEach, deletes: 1)
        let (store, _) = await scannedLaneStore([same, nearly, look])

        store.acceptSuggestions(in: .identical)

        XCTAssertEqual(store.approvedClusterIDs, [same.id])
        XCTAssertEqual(store.decisions.byPath["/dest/same/keep.jpg"], .keep)
        XCTAssertEqual(store.decisions.byPath["/dest/same/d1.jpg"], .delete)
        XCTAssertEqual(store.decisions.byPath["/dest/same/d2.jpg"], .delete)
        let reviewedPaths = Set(store.reviewedDeletionPlan().items.map(\.path))
        XCTAssertEqual(reviewedPaths, ["/dest/same/d1.jpg", "/dest/same/d2.jpg"])
        XCTAssertFalse(store.approvedClusterIDs.contains(nearly.id), "A nearly identical group stays review-only")
        XCTAssertFalse(store.approvedClusterIDs.contains(look.id), "A group to look at stays review-only")
    }

    @MainActor
    func testAcceptNearlyIdenticalLeavesOtherLanesAlone() async throws {
        let same = laneCluster("same", lane: .identical, deletes: 1)
        let nearly = laneCluster("nearly", lane: .nearlyIdentical, deletes: 2)
        let look = laneCluster("look", lane: .lookAtEach, deletes: 1)
        let (store, _) = await scannedLaneStore([same, nearly, look])
        let decisionsBefore = store.decisions

        store.acceptSuggestions(in: .nearlyIdentical)

        XCTAssertEqual(store.approvedClusterIDs, [nearly.id])
        XCTAssertEqual(store.decisions, decisionsBefore, "Suggestions were already in place; accepting only approves the group")
        XCTAssertEqual(store.laneSummaries[.identical]?.groups, 1)
        XCTAssertEqual(store.laneSummaries[.lookAtEach]?.groups, 1)
        XCTAssertEqual(store.laneSummaries[.nearlyIdentical]?.groups, 0)
    }

    @MainActor
    func testAcceptSuggestionsForClustersTakesOnlyTheGivenUnreviewedEligibleGroups() async throws {
        let listed = laneCluster("listed", lane: .nearlyIdentical, deletes: 1)
        let unlisted = laneCluster("unlisted", lane: .nearlyIdentical, deletes: 1)
        let alreadyDone = laneCluster("alreadyDone", lane: .nearlyIdentical, deletes: 1)
        let look = laneCluster("look", lane: .lookAtEach, deletes: 1)
        let (store, _) = await scannedLaneStore([listed, unlisted, alreadyDone, look])
        store.acceptSuggestionsForCluster(alreadyDone)
        let decisionsBefore = store.decisions

        store.acceptSuggestions(forClusters: [listed, alreadyDone, look])

        XCTAssertEqual(store.approvedClusterIDs, [listed.id, alreadyDone.id], "Only listed, eligible, unreviewed groups")
        XCTAssertFalse(store.approvedClusterIDs.contains(unlisted.id))
        XCTAssertFalse(store.approvedClusterIDs.contains(look.id), "A group to look at stays review-only")
        XCTAssertEqual(store.decisions, decisionsBefore)
    }

    @MainActor
    func testAcceptLookAtEachDoesNothing() async throws {
        let look = laneCluster("look", lane: .lookAtEach, deletes: 1)
        let same = laneCluster("same", lane: .identical, deletes: 1)
        let (store, _) = await scannedLaneStore([look, same])
        let decisionsBefore = store.decisions
        let undoManager = UndoManager()
        store.undoManager = undoManager

        store.acceptSuggestions(in: .lookAtEach)

        XCTAssertEqual(store.decisions, decisionsBefore)
        XCTAssertTrue(store.approvedClusterIDs.isEmpty)
        XCTAssertFalse(undoManager.canUndo, "Nothing was accepted, so there is nothing to undo")
    }

    @MainActor
    func testAcceptInLaneSkipsReviewedGroups() async throws {
        let first = laneCluster("first", lane: .identical, deletes: 1)
        let second = laneCluster("second", lane: .identical, deletes: 1)
        let (store, _) = await scannedLaneStore([first, second])
        // The person already flipped the first group's keeper.
        store.setDecision(.delete, forPath: "/dest/first/keep.jpg")
        store.setDecision(.keep, forPath: "/dest/first/d1.jpg")
        XCTAssertEqual(store.approvedClusterIDs, [first.id])

        store.acceptSuggestions(in: .identical)

        XCTAssertEqual(store.decisions.byPath["/dest/first/keep.jpg"], .delete, "A reviewed group keeps its own choice")
        XCTAssertEqual(store.decisions.byPath["/dest/first/d1.jpg"], .keep)
        XCTAssertEqual(store.approvedClusterIDs, [first.id, second.id])
        XCTAssertEqual(store.decisions.byPath["/dest/second/keep.jpg"], .keep)
        XCTAssertEqual(store.decisions.byPath["/dest/second/d1.jpg"], .delete)
    }

    @MainActor
    func testAcceptInLaneIsUndoable() {
        // Synchronous on purpose: UndoManager inside an async XCTest method
        // crashes the Swift task allocator. The run loop is pumped instead.
        let same = laneCluster("same", lane: .identical, deletes: 1)
        let nearly = laneCluster("nearly", lane: .nearlyIdentical, deletes: 1)
        let engine = laneEngine([same, nearly])
        let store = laneStore(engine: engine)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        store.undoManager = undoManager
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        XCTAssertTrue(pumpRunLoop { store.status == .readyToReview })
        let decisionsBefore = store.decisions

        undoManager.beginUndoGrouping()
        store.acceptSuggestions(in: .identical)
        undoManager.endUndoGrouping()
        XCTAssertEqual(store.approvedClusterIDs, [same.id])
        XCTAssertEqual(undoManager.undoActionName, "Accept Identical Copies")

        undoManager.undo()
        XCTAssertTrue(store.approvedClusterIDs.isEmpty)
        XCTAssertEqual(store.decisions, decisionsBefore)
        XCTAssertEqual(store.laneSummaries[.identical]?.groups, 1, "Undo puts the group back in its lane")

        undoManager.redo()
        XCTAssertEqual(store.approvedClusterIDs, [same.id])

        undoManager.beginUndoGrouping()
        store.acceptSuggestions(in: .nearlyIdentical)
        undoManager.endUndoGrouping()
        XCTAssertEqual(undoManager.undoActionName, "Accept Nearly Identical")
        XCTAssertEqual(store.approvedClusterIDs, [same.id, nearly.id])
    }

    @MainActor
    func testFullyMarkedClusterIDs() async throws {
        let marked = laneCluster("marked", lane: .identical, deletes: 2)
        let suggested = laneCluster("suggested", lane: .identical, deletes: 1)
        let unreviewed = laneCluster("unreviewed", lane: .lookAtEach, deletes: 1)
        let (store, _) = await scannedLaneStore([marked, suggested, unreviewed])
        XCTAssertTrue(store.fullyMarkedClusterIDs.isEmpty)

        store.deleteAllInCluster(marked)
        store.acceptSuggestionsForCluster(suggested)
        // Every member marked Delete, but the group was never reviewed.
        var byPath = store.decisions.byPath
        for member in unreviewed.members { byPath[member.path] = .delete }
        store.decisions = DedupeDecisions(byPath: byPath)

        XCTAssertEqual(store.fullyMarkedClusterIDs, [marked.id])
    }

    @MainActor
    func testFreeBatchOfferNilWhenPlanFits() async throws {
        let first = laneCluster("first", lane: .identical, deletes: 1)
        let second = laneCluster("second", lane: .identical, deletes: 1)
        let (store, _) = await scannedLaneStore([first, second])
        store.acceptSuggestions(in: .identical)
        XCTAssertEqual(store.reviewedDeletionPlan().count, 2)

        XCTAssertNil(store.freeBatchOffer(remaining: 2), "A plan that fits needs no batch")
        XCTAssertNil(store.freeBatchOffer(remaining: 100))
        XCTAssertNotNil(store.freeBatchOffer(remaining: 1))

        let withoutScan = laneStore(engine: laneEngine([]))
        XCTAssertNil(withoutScan.freeBatchOffer(remaining: 1), "No scan configuration means no offer")
    }

    @MainActor
    func testPrepareFreeBatchCommitPlanFreezesBatchPlan() async throws {
        let first = laneCluster("first", lane: .identical, deletes: 2)
        let second = laneCluster("second", lane: .identical, deletes: 2)
        let (store, _) = await scannedLaneStore([first, second])
        store.acceptSuggestions(in: .identical)
        XCTAssertEqual(store.reviewedDeletionPlan().count, 4)

        XCTAssertNil(store.prepareFreeBatchCommitPlan(remaining: 100), "A plan that fits has no batch")
        XCTAssertNil(store.preparedCommitPlan, "No offer, no change")

        let offer = try XCTUnwrap(store.freeBatchOffer(remaining: 2))
        let prepared = try XCTUnwrap(store.prepareFreeBatchCommitPlan(remaining: 2))

        XCTAssertEqual(prepared, offer.plan)
        XCTAssertEqual(store.preparedCommitPlan, offer.plan)
        XCTAssertEqual(prepared.count, 2)
        XCTAssertEqual(offer.deferredFileCount, 2)
        XCTAssertEqual(Set(prepared.items.map(\.path)), ["/dest/first/d1.jpg", "/dest/first/d2.jpg"])
    }

    @MainActor
    func testCommitAfterFreeBatchPassesOnlyBatchItemsToEngine() async throws {
        let first = laneCluster("first", lane: .identical, deletes: 2)
        let second = laneCluster("second", lane: .identical, deletes: 2)
        let (store, engine) = await scannedLaneStore([first, second])
        store.acceptSuggestions(in: .identical)
        let prepared = try XCTUnwrap(store.prepareFreeBatchCommitPlan(remaining: 2))

        store.commitReviewed(configuration: DeduplicateConfiguration(destinationPath: "/dest"))

        let commitPlan = try XCTUnwrap(engine.lastCommitPlan)
        XCTAssertEqual(commitPlan, prepared, "The engine commits the frozen batch, not a re-derived plan")
        XCTAssertEqual(commitPlan.count, 2)
        XCTAssertTrue(commitPlan.items.allSatisfy { $0.path.hasPrefix("/dest/first/") })
        XCTAssertNil(store.preparedCommitPlan)
    }

    @MainActor
    func testPreparedCommitCountFollowsThePreparedPlan() async throws {
        let first = laneCluster("first", lane: .identical, deletes: 2)
        let second = laneCluster("second", lane: .identical, deletes: 2)
        let (store, _) = await scannedLaneStore([first, second])
        store.acceptSuggestions(in: .identical)
        XCTAssertNil(store.preparedCommitCount)

        store.prepareReviewedCommitPlan()
        XCTAssertEqual(store.preparedCommitCount, 4)

        store.prepareFreeBatchCommitPlan(remaining: 2)
        XCTAssertEqual(store.preparedCommitCount, 2)

        store.discardPreparedCommitPlan()
        XCTAssertNil(store.preparedCommitCount)

        store.prepareFreeBatchCommitPlan(remaining: 2)
        store.prepareReviewedCommitPlan()
        XCTAssertEqual(store.preparedCommitCount, 4, "An ordinary prepare replaces a prepared batch")
    }

    @MainActor
    func testFreeBatchOfferIsCachedUntilDecisionsChange() async throws {
        let first = laneCluster("first", lane: .identical, deletes: 2)
        let second = laneCluster("second", lane: .identical, deletes: 2)
        let (store, _) = await scannedLaneStore([first, second])
        store.acceptSuggestions(in: .identical)
        let baseline = store.freeBatchOfferComputationCount

        let firstOffer = try XCTUnwrap(store.freeBatchOffer(remaining: 2))
        XCTAssertEqual(store.freeBatchOfferComputationCount, baseline + 1)
        let secondOffer = try XCTUnwrap(store.freeBatchOffer(remaining: 2))
        XCTAssertEqual(store.freeBatchOfferComputationCount, baseline + 1, "The footer asks on every render")
        XCTAssertEqual(firstOffer.plan, secondOffer.plan)

        _ = store.freeBatchOffer(remaining: 3)
        XCTAssertEqual(store.freeBatchOfferComputationCount, baseline + 2, "A new allowance recomputes")

        store.setDecision(.keep, forPath: "/dest/second/d1.jpg")
        _ = store.freeBatchOffer(remaining: 3)
        XCTAssertEqual(store.freeBatchOfferComputationCount, baseline + 3, "A changed decision recomputes")
        _ = store.freeBatchOffer(remaining: 3)
        XCTAssertEqual(store.freeBatchOfferComputationCount, baseline + 3)

        store.approvedClusterIDs.remove(second.id)
        _ = store.freeBatchOffer(remaining: 3)
        XCTAssertEqual(store.freeBatchOfferComputationCount, baseline + 4, "A changed approval recomputes")
    }

    /// Free-batch commit helper: two identical groups, one accepted batch, one deferred.
    @MainActor
    private func commitFreeBatchThenRescan(
        snapshotStore: InMemoryDeduplicateReviewSnapshotStore,
        free: Bool
    ) async throws -> (store: DeduplicateSessionStore, engine: MockDeduplicateEngine, deferred: DuplicateCluster, changed: DuplicateCluster) {
        let batched = laneCluster("batched", lane: .identical, deletes: 2)
        let deferred = laneCluster("deferred", lane: .identical, deletes: 2)
        let changed = laneCluster("changed", lane: .nearlyIdentical, deletes: 1)
        let summary = DeduplicateCommitSummary(deletedCount: 2, failedCount: 0, bytesReclaimed: 200, receiptPath: nil, hardDelete: false)
        let (store, engine) = await scannedLaneStore(
            [batched, deferred, changed],
            commitEvents: [.complete(summary)],
            snapshotStore: snapshotStore
        )
        store.refreshSavedReview(folderPath: "/dest")
        store.acceptSuggestions(in: .identical)
        store.acceptSuggestions(in: .nearlyIdentical)
        // A choice the person made on purpose: keep the second file of a deferred group.
        store.setDecision(.delete, forPath: "/dest/deferred/keep.jpg")
        store.setDecision(.keep, forPath: "/dest/deferred/d1.jpg")
        store.setDecision(.delete, forPath: "/dest/changed/keep.jpg")
        store.setDecision(.keep, forPath: "/dest/changed/d1.jpg")
        if free {
            // Remaining allowance fits the first group only.
            XCTAssertNotNil(store.prepareFreeBatchCommitPlan(remaining: 2))
        } else {
            store.prepareReviewedCommitPlan()
        }
        store.commitReviewed(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let completed = await waitForCondition { store.status == .completed }
        XCTAssertTrue(completed)
        return (store, engine, deferred, changed)
    }

    @MainActor
    // AGENTS-INVARIANT: 29
    func testFreeBatchCommitKeepsSavedReviewForNextScan() async throws {
        let snapshotStore = InMemoryDeduplicateReviewSnapshotStore()
        let (store, engine, deferred, changed) = try await commitFreeBatchThenRescan(snapshotStore: snapshotStore, free: true)

        XCTAssertEqual(engine.lastCommitPlan?.count, 2)
        XCTAssertTrue(snapshotStore.removals.isEmpty, "A free removal keeps the saved review")
        XCTAssertNotNil(snapshotStore.load(folderPath: "/dest"))
        XCTAssertNotNil(store.savedReviewForCurrentFolder)

        // The next scan: the batched group is gone (moved to the Trash) and one
        // file of the "changed" group no longer has the identity that was saved.
        let changedNow = changed
        engine.clustersToEmit = [deferred, changedNow]
        let moved = laneSnapshot([deferred, changedNow], overriding: [
            "/dest/changed/d1.jpg": FileIdentity(size: 100, digest: "edited-after-review"),
        ])
        engine.summary = DeduplicateSummary(scanSnapshot: moved)
        let commitCallsBefore = engine.lastCommitPlan
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)

        // Unchanged file: the saved choice returns.
        XCTAssertEqual(store.decisions.byPath["/dest/deferred/keep.jpg"], .delete)
        XCTAssertEqual(store.decisions.byPath["/dest/deferred/d1.jpg"], .keep)
        XCTAssertTrue(store.approvedClusterIDs.contains(deferred.id))
        // Changed file: its saved Keep is dropped and the fresh suggestion applies.
        XCTAssertEqual(store.decisions.byPath["/dest/changed/d1.jpg"], .delete)
        XCTAssertFalse(store.approvedClusterIDs.contains(changed.id), "A group whose files changed needs another look")
        XCTAssertGreaterThan(store.restoredReview?.droppedDecisionCount ?? 0, 0)
        // Restoring never builds a plan or approves a commit.
        XCTAssertNil(store.preparedCommitPlan)
        XCTAssertNil(store.preparedCommitCount)
        XCTAssertFalse(store.wantsFreeBatchConfirmation)
        XCTAssertEqual(engine.lastCommitPlan, commitCallsBefore, "Restoring committed nothing")
    }

    /// #301: accepting a lane rebuilt `decisions` from the paths alone and dropped
    /// the person's pair keep-overrides.
    @MainActor
    // AGENTS-INVARIANT: 14
    func testAcceptLanePreservesPairKeepOverrides() async throws {
        var still = PhotoCandidate(path: "/dest/live/d1.heic", size: 100, modificationTime: 0)
        still.pairedPath = "/dest/live/d1.mov"
        still.isLivePhotoStill = true
        // The kept still owns a movie of its own, so the dropped still's movie is a duplicate.
        var keeper = PhotoCandidate(path: "/dest/live/keep.heic", size: 100, modificationTime: 0)
        keeper.pairedPath = "/dest/live/keep.mov"
        keeper.isLivePhotoStill = true
        let members = [keeper, still]
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: members,
            suggestedKeeperIDs: [members[0].id],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
        )
        let engine = laneEngine([cluster])
        engine.summary = DeduplicateSummary(scanSnapshot: laneSnapshot([cluster], overriding: [
            "/dest/live/d1.mov": FileIdentity(size: 100, digest: "live-movie"),
        ]))
        let store = laneStore(engine: engine)
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        // The person chose to keep the movie half of the Live Photo.
        store.decisions = DedupeDecisions(byPath: store.decisions.byPath, pairKeepOverrides: ["/dest/live/d1.mov"])

        store.acceptSuggestions(in: .identical)

        XCTAssertEqual(store.approvedClusterIDs, [cluster.id])
        XCTAssertEqual(store.decisions.pairKeepOverrides, ["/dest/live/d1.mov"], "Accepting a lane keeps the person's override")
        let plan = store.reviewedDeletionPlan()
        XCTAssertTrue(plan.items.contains { $0.path == "/dest/live/d1.heic" })
        XCTAssertFalse(plan.items.contains { $0.path == "/dest/live/d1.mov" }, "The plan honours the override")

        // Premise: without the override the movie follows its still into the plan.
        var withoutOverride = store.decisions
        withoutOverride.pairKeepOverrides = []
        let unprotected = DeduplicationPlanner.plan(
            decisions: withoutOverride,
            clusters: [cluster],
            configuration: DeduplicateConfiguration(destinationPath: "/dest"),
            snapshot: engine.summary.scanSnapshot
        )
        XCTAssertTrue(unprotected.items.contains { $0.path == "/dest/live/d1.mov" })
    }

    /// #302: "more are waiting" was view state, lost if the view was rebuilt mid-commit.
    @MainActor
    func testFreeBatchDeferredCountLivesInTheStoreThroughTheCommit() async throws {
        let snapshotStore = InMemoryDeduplicateReviewSnapshotStore()
        let (store, engine, _, _) = try await commitFreeBatchThenRescan(snapshotStore: snapshotStore, free: true)

        XCTAssertEqual(store.status, .completed)
        XCTAssertEqual(store.freeBatchDeferredFileCount, 3, "Still there after the commit; no view had to remember it")

        // A new scan, a discarded prepare, an ordinary prepare and a reset each clear it.
        let next = laneCluster("next", lane: .identical, deletes: 2)
        let later = laneCluster("later", lane: .identical, deletes: 2)
        engine.clustersToEmit = [next, later]
        engine.summary = DeduplicateSummary(scanSnapshot: laneSnapshot([next, later]))
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        XCTAssertNil(store.freeBatchDeferredFileCount, "A new scan starts clean")
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        store.acceptSuggestions(in: .identical)
        XCTAssertNotNil(store.prepareFreeBatchCommitPlan(remaining: 2))
        XCTAssertEqual(store.freeBatchDeferredFileCount, 2)
        store.discardPreparedCommitPlan()
        XCTAssertNil(store.freeBatchDeferredFileCount, "Cancelling the dialog forgets the batch")
        store.prepareFreeBatchCommitPlan(remaining: 2)
        store.prepareReviewedCommitPlan()
        XCTAssertNil(store.freeBatchDeferredFileCount, "An ordinary prepare replaces the batch")
        store.prepareFreeBatchCommitPlan(remaining: 2)
        XCTAssertEqual(store.freeBatchDeferredFileCount, 2)
        store.reset()
        XCTAssertNil(store.freeBatchDeferredFileCount)
    }

    /// #302: the free-batch flag is read when a commit completes. An ordinary commit
    /// that follows on the same store must not inherit it.
    @MainActor
    func testOrdinaryCommitAfterFreeBatchCommitOnSameStoreRemovesSavedReview() async throws {
        let snapshotStore = InMemoryDeduplicateReviewSnapshotStore()
        let (store, engine, deferred, changed) = try await commitFreeBatchThenRescan(snapshotStore: snapshotStore, free: true)
        XCTAssertTrue(snapshotStore.removals.isEmpty, "The free batch kept the saved review")
        XCTAssertEqual(engine.lastCommitPlan?.count, 2)

        engine.clustersToEmit = [deferred, changed]
        engine.summary = DeduplicateSummary(scanSnapshot: laneSnapshot([deferred, changed]))
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        store.acceptSuggestions(in: .identical)
        store.acceptSuggestions(in: .nearlyIdentical)
        store.prepareReviewedCommitPlan()
        store.commitReviewed(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let completed = await waitForCondition { store.status == .completed && engine.lastCommitPlan?.count == 3 }
        XCTAssertTrue(completed)

        XCTAssertEqual(engine.lastCommitPlan?.count, 3, "The ordinary commit moves everything reviewed, not a batch")
        XCTAssertEqual(snapshotStore.removals, ["/dest"], "An ordinary commit removes the saved review")
        XCTAssertNil(store.savedReviewForCurrentFolder)
        XCTAssertNil(store.freeBatchDeferredFileCount)
    }

    /// #302: a prepare during a commit would flip the free-batch flag the commit reads
    /// when it completes, so the store refuses it rather than trusting the view.
    @MainActor
    func testPrepareIsRefusedWhileACommitIsRunning() async throws {
        let first = laneCluster("first", lane: .identical, deletes: 2)
        let second = laneCluster("second", lane: .identical, deletes: 2)
        let summary = DeduplicateCommitSummary(deletedCount: 4, failedCount: 0, bytesReclaimed: 400, receiptPath: nil, hardDelete: false)
        let snapshotStore = InMemoryDeduplicateReviewSnapshotStore()
        let (store, _) = await scannedLaneStore([first, second], commitEvents: [.complete(summary)], snapshotStore: snapshotStore)
        store.acceptSuggestions(in: .identical)
        store.prepareReviewedCommitPlan()
        store.commitReviewed(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        XCTAssertEqual(store.status, .committing)

        XCTAssertNil(store.prepareFreeBatchCommitPlan(remaining: 2), "No free batch while a commit runs")
        XCTAssertNil(store.preparedCommitPlan)
        XCTAssertNil(store.freeBatchDeferredFileCount)
        store.prepareReviewedCommitPlan()
        XCTAssertNil(store.preparedCommitPlan, "No plan is frozen while a commit runs")

        let completed = await waitForCondition { store.status == .completed }
        XCTAssertTrue(completed)
        XCTAssertEqual(snapshotStore.removals, ["/dest"], "The running commit stayed an ordinary one")
    }

    /// #301: accepting one group's suggestions rebuilt `decisions` from the paths
    /// alone and dropped the person's pair keep-overrides.
    @MainActor
    // AGENTS-INVARIANT: 14
    func testAcceptClusterSuggestionsPreservesPairKeepOverrides() async throws {
        var still = PhotoCandidate(path: "/dest/live/d1.heic", size: 100, modificationTime: 0)
        still.pairedPath = "/dest/live/d1.mov"
        still.isLivePhotoStill = true
        let members = [PhotoCandidate(path: "/dest/live/keep.heic", size: 100, modificationTime: 0), still]
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: members,
            suggestedKeeperIDs: [members[0].id],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
        )
        let engine = laneEngine([cluster])
        engine.summary = DeduplicateSummary(scanSnapshot: laneSnapshot([cluster], overriding: [
            "/dest/live/d1.mov": FileIdentity(size: 100, digest: "live-movie"),
        ]))
        let store = laneStore(engine: engine)
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        // The person chose to keep the movie half of the Live Photo.
        store.decisions = DedupeDecisions(byPath: store.decisions.byPath, pairKeepOverrides: ["/dest/live/d1.mov"])

        store.acceptSuggestionsForCluster(cluster)

        XCTAssertEqual(store.approvedClusterIDs, [cluster.id])
        XCTAssertEqual(store.decisions.pairKeepOverrides, ["/dest/live/d1.mov"], "Accepting a group keeps the person's override")
        let plan = store.reviewedDeletionPlan()
        XCTAssertTrue(plan.items.contains { $0.path == "/dest/live/d1.heic" })
        XCTAssertFalse(plan.items.contains { $0.path == "/dest/live/d1.mov" }, "The plan honours the override")
    }

    /// Keep All in a group rebuilt `decisions` from the paths alone and dropped
    /// the person's pair keep-overrides.
    @MainActor
    // AGENTS-INVARIANT: 14
    func testKeepAllInClusterPreservesPairKeepOverrides() async throws {
        var still = PhotoCandidate(path: "/dest/live/d1.heic", size: 100, modificationTime: 0)
        still.pairedPath = "/dest/live/d1.mov"
        still.isLivePhotoStill = true
        let members = [PhotoCandidate(path: "/dest/live/keep.heic", size: 100, modificationTime: 0), still]
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: members,
            suggestedKeeperIDs: [members[0].id],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
        )
        let engine = laneEngine([cluster])
        engine.summary = DeduplicateSummary(scanSnapshot: laneSnapshot([cluster], overriding: [
            "/dest/live/d1.mov": FileIdentity(size: 100, digest: "live-movie"),
        ]))
        let store = laneStore(engine: engine)
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        store.decisions = DedupeDecisions(byPath: store.decisions.byPath, pairKeepOverrides: ["/dest/live/d1.mov"])

        store.keepAllInCluster(cluster)

        XCTAssertEqual(store.approvedClusterIDs, [cluster.id])
        XCTAssertEqual(store.decisions.pairKeepOverrides, ["/dest/live/d1.mov"], "Keep All keeps the person's override")
        XCTAssertEqual(store.decisions.byPath["/dest/live/d1.heic"], .keep)
    }

    /// A commit that moved nothing (every item failed or was skipped) has not used
    /// up the person's review, so the saved review stays for the next scan.
    @MainActor
    func testCommitThatMovedNothingKeepsSavedReview() async throws {
        let snapshotStore = InMemoryDeduplicateReviewSnapshotStore()
        let cluster = laneCluster("only", lane: .identical, deletes: 2)
        let nothingMoved = DeduplicateCommitSummary(deletedCount: 0, failedCount: 2, bytesReclaimed: 0, receiptPath: nil, hardDelete: false)
        let (store, _) = await scannedLaneStore([cluster], commitEvents: [.complete(nothingMoved)], snapshotStore: snapshotStore)
        store.refreshSavedReview(folderPath: "/dest")
        store.acceptSuggestions(in: .identical)
        store.prepareReviewedCommitPlan()
        store.commitReviewed(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let completed = await waitForCondition { store.status == .completed }
        XCTAssertTrue(completed)

        XCTAssertEqual(store.commitSummary?.deletedCount, 0)
        XCTAssertTrue(snapshotStore.removals.isEmpty, "Nothing moved, so the review work is not spent")
        XCTAssertNotNil(snapshotStore.load(folderPath: "/dest"))
        XCTAssertNotNil(store.savedReviewForCurrentFolder)
    }

    /// One file moved and one failed: the review is spent, as before.
    @MainActor
    func testCommitThatMovedSomethingStillRemovesSavedReviewEvenWithFailures() async throws {
        let snapshotStore = InMemoryDeduplicateReviewSnapshotStore()
        let cluster = laneCluster("only", lane: .identical, deletes: 2)
        let partial = DeduplicateCommitSummary(deletedCount: 1, failedCount: 1, bytesReclaimed: 100, receiptPath: nil, hardDelete: false)
        let (store, _) = await scannedLaneStore([cluster], commitEvents: [.complete(partial)], snapshotStore: snapshotStore)
        store.refreshSavedReview(folderPath: "/dest")
        store.acceptSuggestions(in: .identical)
        store.prepareReviewedCommitPlan()
        store.commitReviewed(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let completed = await waitForCondition { store.status == .completed }
        XCTAssertTrue(completed)

        XCTAssertEqual(snapshotStore.removals, ["/dest"])
        XCTAssertNil(store.savedReviewForCurrentFolder)
    }

    @MainActor
    func testOrdinaryCommitStillRemovesSavedReview() async throws {
        let snapshotStore = InMemoryDeduplicateReviewSnapshotStore()
        let (store, _, _, _) = try await commitFreeBatchThenRescan(snapshotStore: snapshotStore, free: false)

        XCTAssertEqual(snapshotStore.removals, ["/dest"])
        XCTAssertNil(snapshotStore.load(folderPath: "/dest"))
        XCTAssertNil(store.savedReviewForCurrentFolder)
        XCTAssertNil(store.restoredReview)
    }

    // AGENTS-INVARIANT: 19
    @MainActor
    func testCancelDuringCommitRetainsSecurityScopeAndWaitsForStreamCompletion() async throws {
        let cluster = laneCluster("only", lane: .identical, deletes: 1)
        let controllableEngine = ControllableCommitDeduplicateEngine(clusters: [cluster])
        let store = DeduplicateSessionStore(
            engine: controllableEngine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: defaults),
            reviewSnapshotStore: InMemoryDeduplicateReviewSnapshotStore()
        )
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        store.acceptSuggestions(in: .identical)
        store.prepareReviewedCommitPlan()

        var scopeClosed = false
        let scope = SecurityScopedFolderAccess(accessedURLs: [URL(fileURLWithPath: "/dest")]) { _ in
            scopeClosed = true
        }
        store.commitReviewed(
            configuration: DeduplicateConfiguration(destinationPath: "/dest"),
            securityScope: scope
        )
        XCTAssertEqual(store.status, .committing)

        store.cancel()

        XCTAssertEqual(controllableEngine.cancelCalls, 1)
        XCTAssertFalse(scopeClosed, "Security scope must stay open until the commit stream finishes")
        XCTAssertEqual(store.status, .committing, "Status must wait for commit stream finalization rather than snapping to idle")

        controllableEngine.finishCommit(summary: DeduplicateCommitSummary(
            deletedCount: 0,
            failedCount: 0,
            bytesReclaimed: 0,
            receiptPath: nil,
            hardDelete: false
        ))
        let settled = await waitForCondition { store.status == .completed }
        XCTAssertTrue(settled)
        XCTAssertTrue(scopeClosed, "Security scope must close once the commit stream completes")
    }

    // AGENTS-INVARIANT: 19
    @MainActor
    func testResetWhileCancelledCommitWindsDownIsRefusedAndStoreRecovers() async throws {
        let cluster = laneCluster("only", lane: .identical, deletes: 1)
        let controllableEngine = ControllableCommitDeduplicateEngine(clusters: [cluster])
        let store = DeduplicateSessionStore(
            engine: controllableEngine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: defaults),
            reviewSnapshotStore: InMemoryDeduplicateReviewSnapshotStore()
        )
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        store.acceptSuggestions(in: .identical)
        store.prepareReviewedCommitPlan()

        var scopeClosed = false
        let scope = SecurityScopedFolderAccess(accessedURLs: [URL(fileURLWithPath: "/dest")]) { _ in
            scopeClosed = true
        }
        store.commitReviewed(
            configuration: DeduplicateConfiguration(destinationPath: "/dest"),
            securityScope: scope
        )
        store.cancel()
        XCTAssertTrue(store.isCancelling)

        // Negative: a reset (Change Folder, abandon review) while the executor is still finishing
        // its Trash unit must not tear down the stream, the epoch or the security scope.
        store.reset()
        XCTAssertEqual(store.status, .committing, "Reset must not snap a winding-down commit to idle")
        XCTAssertTrue(store.isCancelling)
        XCTAssertFalse(scopeClosed, "Reset must not close the scope under the running executor")

        controllableEngine.finishCommit(summary: DeduplicateCommitSummary(
            deletedCount: 0,
            failedCount: 0,
            bytesReclaimed: 0,
            receiptPath: nil,
            hardDelete: false
        ))
        let settled = await waitForCondition { store.status == .completed }
        XCTAssertTrue(settled, "The commit stream's completion must still be applied after a refused reset")
        XCTAssertFalse(store.isCancelling)
        XCTAssertTrue(scopeClosed)

        // Positive: once the commit has settled, reset works and the store can scan again.
        store.reset()
        XCTAssertEqual(store.status, .idle)
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let rescanned = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(rescanned, "The store must accept a new scan after the cancelled commit settles")
    }

    // AGENTS-INVARIANT: 19
    @MainActor
    func testResetDuringRevertIsRefusedUntilTheRevertStreamFinishes() async throws {
        let controllableEngine = ControllableCommitDeduplicateEngine(clusters: [])
        let store = DeduplicateSessionStore(
            engine: controllableEngine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: defaults),
            reviewSnapshotStore: InMemoryDeduplicateReviewSnapshotStore()
        )
        var scopeClosed = false
        let scope = SecurityScopedFolderAccess(accessedURLs: [URL(fileURLWithPath: "/dest")]) { _ in
            scopeClosed = true
        }
        store.revert(
            receiptURL: URL(fileURLWithPath: "/dest/.organize_logs/dedupe_audit_receipt_test.json"),
            destinationRoot: "/dest",
            securityScope: scope
        )
        store.reset()
        XCTAssertEqual(store.status, .reverting)
        XCTAssertFalse(scopeClosed)
        XCTAssertEqual(controllableEngine.cancelCalls, 0, "A refused reset must not cancel the engine")

        controllableEngine.finishRevertWithoutComplete()
        let idle = await waitForCondition { store.status == .idle }
        XCTAssertTrue(idle)
        XCTAssertTrue(scopeClosed)
    }

    // AGENTS-INVARIANT: 19
    @MainActor
    func testCancelDuringRevertRetainsScopeRejectsReentrantStartAndSettlesOnExitWithoutComplete() async throws {
        let controllableEngine = ControllableCommitDeduplicateEngine(clusters: [])
        let store = DeduplicateSessionStore(
            engine: controllableEngine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: defaults),
            reviewSnapshotStore: InMemoryDeduplicateReviewSnapshotStore()
        )

        var revertScopeClosed = false
        let revertScope = SecurityScopedFolderAccess(accessedURLs: [URL(fileURLWithPath: "/dest")]) { _ in
            revertScopeClosed = true
        }
        store.revert(
            receiptURL: URL(fileURLWithPath: "/dest/.organize_logs/dedupe_audit_receipt_test.json"),
            destinationRoot: "/dest",
            securityScope: revertScope
        )
        XCTAssertEqual(store.status, .reverting)

        store.cancel()
        XCTAssertTrue(store.isCancelling)
        XCTAssertFalse(revertScopeClosed)
        XCTAssertEqual(store.status, .reverting)

        // Negative: starting a new scan while cancelling must be refused and close its passed scope.
        var rejectedScopeClosed = false
        let rejectedScope = SecurityScopedFolderAccess(accessedURLs: [URL(fileURLWithPath: "/dest")]) { _ in
            rejectedScopeClosed = true
        }
        store.startScan(
            configuration: DeduplicateConfiguration(destinationPath: "/dest"),
            securityScope: rejectedScope
        )
        XCTAssertTrue(rejectedScopeClosed, "Refused re-entrant startScan must close its passed scope")
        XCTAssertEqual(store.status, .reverting)

        // Positive: finishing stream without `.complete` (e.g. cancelled before first mutation) returns cleanly to `.idle`.
        controllableEngine.finishRevertWithoutComplete()
        let idle = await waitForCondition { store.status == .idle }
        XCTAssertTrue(idle)
        XCTAssertFalse(store.isCancelling)
        XCTAssertTrue(revertScopeClosed)
    }

    // AGENTS-INVARIANT: 19
    @MainActor
    func testCancelDuringScanStillReturnsToIdleAndClosesScopeImmediately() async throws {
        let controllableEngine = ControllableCommitDeduplicateEngine(clusters: [], holdScanOpen: true)
        let store = DeduplicateSessionStore(
            engine: controllableEngine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: defaults),
            reviewSnapshotStore: InMemoryDeduplicateReviewSnapshotStore()
        )
        var scanScopeClosed = false
        let scanScope = SecurityScopedFolderAccess(accessedURLs: [URL(fileURLWithPath: "/dest")]) { _ in
            scanScopeClosed = true
        }

        store.startScan(
            configuration: DeduplicateConfiguration(destinationPath: "/dest"),
            securityScope: scanScope
        )
        XCTAssertEqual(store.status, .scanning)

        store.cancel()

        XCTAssertEqual(store.status, .idle, "Non-mutating scan cancel must still snap cleanly to idle")
        XCTAssertFalse(store.isCancelling)
        XCTAssertTrue(scanScopeClosed, "Scan security scope must close immediately on cancel")
    }

    // AGENTS-INVARIANT: 6
    @MainActor
    func testSetDecisionInOverlappingNearClusterApprovesOnlyThatCluster() async throws {
        let copyA = PhotoCandidate(path: "/dest/a.jpg", size: 100, modificationTime: 0)
        let copyB = PhotoCandidate(path: "/dest/b.jpg", size: 100, modificationTime: 0)
        let lookAlike = PhotoCandidate(path: "/dest/c.jpg", size: 100, modificationTime: 0)
        let exact = DuplicateCluster(
            id: UUID(),
            kind: .exactDuplicate,
            members: [copyA, copyB],
            suggestedKeeperIDs: [copyA.id],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate), warnings: [])
        )
        let near = DuplicateCluster(
            id: UUID(),
            kind: .nearDuplicate,
            members: [lookAlike, copyA, copyB],
            suggestedKeeperIDs: [lookAlike.id],
            bytesIfPruned: 200,
            annotation: ClusterAnnotation(confidence: .medium, matchReason: MatchReason(kind: .nearDuplicate), warnings: [])
        )
        let snapshot = DeduplicateScanSnapshot(identitiesByPath: [
            copyA.path: FileIdentity(size: 100, digest: "d-same"),
            copyB.path: FileIdentity(size: 100, digest: "d-same"),
            lookAlike.path: FileIdentity(size: 100, digest: "d-near"),
        ])
        let engine = MockDeduplicateEngine()
        engine.clustersToEmit = [exact, near]
        engine.summary = DeduplicateSummary(scanSnapshot: snapshot)
        let store = DeduplicateSessionStore(
            engine: engine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: defaults),
            reviewSnapshotStore: InMemoryDeduplicateReviewSnapshotStore()
        )
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)

        // Suggested decisions must preserve copyA as Keep even though near cluster follows exact.
        XCTAssertEqual(store.decisions.byPath[copyA.path], .keep)
        XCTAssertEqual(store.decisions.byPath[lookAlike.path], .keep)

        // Toggling copyA while viewing the near cluster must approve ONLY the near cluster,
        // not the overlapping exact cluster.
        store.setDecision(.keep, forPath: copyA.path, inCluster: near.id)
        XCTAssertEqual(store.approvedClusterIDs, [near.id])
        XCTAssertFalse(store.approvedClusterIDs.contains(exact.id))

        // Negative: passing an unknown cluster ID updates the decision without approving any extra cluster.
        let unknownID = UUID()
        store.setDecision(.keep, forPath: copyB.path, inCluster: unknownID)
        XCTAssertEqual(store.approvedClusterIDs, [near.id])
        XCTAssertFalse(store.approvedClusterIDs.contains(unknownID))
        XCTAssertEqual(store.decisions.byPath[copyB.path], .keep)

        // Positive: setDecision preserves existing pairKeepOverrides.
        store.decisions = DedupeDecisions(
            byPath: store.decisions.byPath,
            pairKeepOverrides: ["/dest/live.mov"]
        )
        store.setDecision(.delete, forPath: copyB.path, inCluster: exact.id)
        XCTAssertTrue(store.decisions.pairKeepOverrides.contains("/dest/live.mov"))
        XCTAssertEqual(store.approvedClusterIDs, [near.id, exact.id])
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testSetDecisionDeleteOnProtectedMemberDoesNotApproveCluster() async throws {
        let protectedCopy = PhotoCandidate(path: "/dest/Protected/a.jpg", size: 100, modificationTime: 0)
        let otherCopy = PhotoCandidate(path: "/dest/other/b.jpg", size: 100, modificationTime: 0)
        let cluster = DuplicateCluster(
            id: UUID(),
            kind: .exactDuplicate,
            members: [protectedCopy, otherCopy],
            suggestedKeeperIDs: [protectedCopy.id],
            bytesIfPruned: 100
        )
        let engine = MockDeduplicateEngine()
        engine.clustersToEmit = [cluster]
        engine.summary = DeduplicateSummary(scanSnapshot: testScanSnapshot(for: [cluster]))
        let store = DeduplicateSessionStore(
            engine: engine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: defaults),
            reviewSnapshotStore: InMemoryDeduplicateReviewSnapshotStore()
        )
        let rules = ResolvedDeduplicateFolderRules(
            protectedFolders: ["/dest/Protected"],
            preferredFolders: [],
            problems: []
        )
        store.startScan(
            configuration: DeduplicateConfiguration(destinationPath: "/dest", protectedFolders: ["/dest/Protected"]),
            folderRules: rules
        )
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)

        store.setDecision(.delete, forPath: protectedCopy.path, inCluster: cluster.id)
        XCTAssertTrue(store.approvedClusterIDs.isEmpty, "Refused Delete on protected member must not approve the group")
        XCTAssertNotEqual(store.decisions.byPath[protectedCopy.path], .delete)
    }
}

@MainActor
private final class ControllableCommitDeduplicateEngine: DeduplicateEngine {
    let clusters: [DuplicateCluster]
    let holdScanOpen: Bool
    var cancelCalls = 0
    private var scanContinuation: AsyncThrowingStream<DeduplicateEvent, Error>.Continuation?
    private var commitContinuation: AsyncThrowingStream<DeduplicateCommitEvent, Error>.Continuation?
    private var revertContinuation: AsyncThrowingStream<DeduplicateCommitEvent, Error>.Continuation?

    init(clusters: [DuplicateCluster], holdScanOpen: Bool = false) {
        self.clusters = clusters
        self.holdScanOpen = holdScanOpen
    }

    func scan(_ configuration: DeduplicateConfiguration) throws -> AsyncThrowingStream<DeduplicateEvent, Error> {
        let clusters = self.clusters
        let hold = self.holdScanOpen
        return AsyncThrowingStream { continuation in
            if hold {
                self.scanContinuation = continuation
                continuation.yield(.startup)
                return
            }
            for cluster in clusters {
                continuation.yield(.clusterDiscovered(cluster))
            }
            continuation.yield(.complete(DeduplicateSummary(
                clusterCounts: [.exactDuplicate: clusters.count],
                totalRecoverableBytes: 100,
                totalCandidatesScanned: clusters.flatMap(\.members).count
            )))
            continuation.finish()
        }
    }

    func cancelCurrentScan() {
        cancelCalls += 1
    }

    func commit(
        plan: DeduplicationPlan,
        configuration: DeduplicateConfiguration
    ) throws -> AsyncThrowingStream<DeduplicateCommitEvent, Error> {
        AsyncThrowingStream { continuation in
            self.commitContinuation = continuation
            continuation.yield(.started(totalToDelete: plan.items.count))
        }
    }

    func finishCommit(summary: DeduplicateCommitSummary) {
        commitContinuation?.yield(.complete(summary))
        commitContinuation?.finish()
        commitContinuation = nil
    }

    func revert(receiptURL: URL, destinationRoot: String) throws -> AsyncThrowingStream<DeduplicateCommitEvent, Error> {
        AsyncThrowingStream { continuation in
            self.revertContinuation = continuation
            continuation.yield(.started(totalToDelete: 1))
        }
    }

    func finishRevertWithoutComplete() {
        revertContinuation?.finish()
        revertContinuation = nil
    }
}

extension DeduplicateSessionStoreTests {
    // AGENTS-INVARIANT: 6
    @MainActor
    func testReview21WeakKeep() async throws {
        let group = laneCluster("weak", lane: .lookAtEach, deletes: 2)
        let (store, _) = await scannedLaneStore([group])
        XCTAssertFalse(DeduplicationPlanner.isAutomaticCommitEligible(group))
        XCTAssertTrue(store.reviewedDeletionPlan().items.isEmpty)
        store.setDecision(.keep, forPath: group.members[1].path, inCluster: group.id)
        XCTAssertEqual(store.reviewedDeletionPlan().items.map(\.path), [])
    }
}
