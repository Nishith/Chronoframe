import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// Recording engine for the protection tests: counts scans and commits, and can hold a
/// commit open so a test can change the folder rules while it runs.
@MainActor
private final class ProtectionTestEngine: DeduplicateEngine {
    let clusters: [DuplicateCluster]
    let summary: DeduplicateSummary
    var holdsCommitOpen = false
    /// Thrown from `commit` itself (the real engine's guard throws before any stream exists).
    var commitThrows: Error?
    /// Finishes the commit stream with this error instead of completing.
    var commitStreamFails: Error?
    private(set) var scanCount = 0
    private(set) var commitCount = 0
    private(set) var commitPlans: [DeduplicationPlan] = []
    private(set) var commitConfigurations: [DeduplicateConfiguration] = []
    private var heldContinuation: AsyncThrowingStream<DeduplicateCommitEvent, Error>.Continuation?

    init(clusters: [DuplicateCluster], summary: DeduplicateSummary) {
        self.clusters = clusters
        self.summary = summary
    }

    func scan(_ configuration: DeduplicateConfiguration) throws -> AsyncThrowingStream<DeduplicateEvent, Error> {
        scanCount += 1
        let clusters = clusters
        let summary = summary
        return AsyncThrowingStream { continuation in
            Task { @MainActor in
                continuation.yield(.startup)
                for cluster in clusters {
                    continuation.yield(.clusterDiscovered(cluster))
                }
                continuation.yield(.complete(summary))
                continuation.finish()
            }
        }
    }

    func cancelCurrentScan() {}

    func commit(
        plan: DeduplicationPlan,
        configuration: DeduplicateConfiguration
    ) throws -> AsyncThrowingStream<DeduplicateCommitEvent, Error> {
        commitCount += 1
        commitPlans.append(plan)
        commitConfigurations.append(configuration)
        if let commitThrows { throw commitThrows }
        let holds = holdsCommitOpen
        let failure = commitStreamFails
        return AsyncThrowingStream { continuation in
            if let failure {
                continuation.finish(throwing: failure)
            } else if holds {
                self.heldContinuation = continuation
            } else {
                continuation.yield(.complete(Self.completion))
                continuation.finish()
            }
        }
    }

    func finishHeldCommit() {
        heldContinuation?.yield(.complete(Self.completion))
        heldContinuation?.finish()
        heldContinuation = nil
    }

    func revert(receiptURL: URL, destinationRoot: String) throws -> AsyncThrowingStream<DeduplicateCommitEvent, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    private static let completion = DeduplicateCommitSummary(
        deletedCount: 1,
        failedCount: 0,
        bytesReclaimed: 10,
        receiptPath: nil,
        hardDelete: false
    )
}

final class DeduplicateSessionStoreProtectionTests: XCTestCase {
    private let root = "/dest"
    private let albums = "/dest/Albums"
    private let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)

    // Group A: exact, automatically eligible; two protected copies, neither is the suggested keeper.
    // Without protection the two copies in Albums are removed; with it, only the other copy is.
    private let keeperA = PhotoCandidate(path: "/dest/x/a-keep.jpg", size: 100, modificationTime: 0)
    private let protectedA = PhotoCandidate(path: "/dest/Albums/a-prot.jpg", size: 100, modificationTime: 0)
    private let protectedA2 = PhotoCandidate(path: "/dest/Albums/a-prot2.jpg", size: 100, modificationTime: 0)
    // Groups B and C: exact, eligible, nothing protected.
    private let keeperB = PhotoCandidate(path: "/dest/x/b-keep.jpg", size: 10, modificationTime: 0)
    private let dupB = PhotoCandidate(path: "/dest/x/b-dup.jpg", size: 10, modificationTime: 0)
    private let keeperC = PhotoCandidate(path: "/dest/x/c-keep.jpg", size: 10, modificationTime: 0)
    private let dupC = PhotoCandidate(path: "/dest/x/c-dup.jpg", size: 10, modificationTime: 0)
    // Group N: near duplicates with high confidence (the nearly identical lane); one copy is protected.
    private let keeperN = PhotoCandidate(path: "/dest/x/n-keep.jpg", size: 10, modificationTime: 0)
    private let protectedN = PhotoCandidate(path: "/dest/Albums/n-prot.jpg", size: 70, modificationTime: 0)

    private var protectedPaths: Set<String> { [protectedA.path, protectedA2.path, protectedN.path] }

    private func cluster(
        kind: ClusterKind,
        members: [PhotoCandidate],
        confidence: ConfidenceLevel = .high
    ) -> DuplicateCluster {
        DuplicateCluster(
            kind: kind,
            members: members,
            suggestedKeeperIDs: [members[0].id],
            bytesIfPruned: 10,
            annotation: ClusterAnnotation(confidence: confidence, matchReason: MatchReason(kind: kind))
        )
    }

    private lazy var groupA = cluster(kind: .exactDuplicate, members: [keeperA, protectedA, protectedA2])
    private lazy var groupB = cluster(kind: .exactDuplicate, members: [keeperB, dupB])
    private lazy var groupC = cluster(kind: .exactDuplicate, members: [keeperC, dupC])
    private lazy var groupN = cluster(kind: .nearDuplicate, members: [keeperN, protectedN])
    private var allGroups: [DuplicateCluster] { [groupA, groupB, groupC, groupN] }

    /// Members of an exact group share one identity; everything else is unique by path.
    private func snapshot(_ clusters: [DuplicateCluster]) -> DeduplicateScanSnapshot {
        var identities: [String: FileIdentity] = [:]
        for cluster in clusters {
            for member in cluster.members {
                let digest = cluster.kind == .exactDuplicate ? "exact-\(cluster.id.uuidString)" : "path-\(member.path)"
                identities[member.path] = FileIdentity(size: member.size, digest: digest)
                if let partner = member.pairedPath {
                    identities[partner] = FileIdentity(size: member.size, digest: "path-\(partner)")
                }
            }
        }
        return DeduplicateScanSnapshot(identitiesByPath: identities)
    }

    @MainActor
    private func makeEngine(_ clusters: [DuplicateCluster]) -> ProtectionTestEngine {
        ProtectionTestEngine(clusters: clusters, summary: DeduplicateSummary(scanSnapshot: snapshot(clusters)))
    }

    @MainActor
    private func makeStore(
        engine: ProtectionTestEngine,
        snapshotStore: InMemoryDeduplicateReviewSnapshotStore = InMemoryDeduplicateReviewSnapshotStore(),
        debounce: UInt64 = 60_000_000_000
    ) -> DeduplicateSessionStore {
        let suiteName = temporaryDefaultsSuiteName("DeduplicateSessionStoreProtectionTests")
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let fixedNow = self.fixedNow
        return DeduplicateSessionStore(
            engine: engine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: defaults),
            reviewSnapshotStore: snapshotStore,
            now: { fixedNow },
            saveDebounceNanoseconds: debounce
        )
    }

    private func configuration(protecting folders: [String] = []) -> DeduplicateConfiguration {
        DeduplicateConfiguration(
            destinationPath: root,
            treatRawJpegPairsAsUnit: true,
            treatLivePhotoPairsAsUnit: true,
            protectedFolders: folders
        )
    }

    private func rules(
        protecting folders: [String] = [],
        problems: [DeduplicateFolderRulesProblem] = []
    ) -> ResolvedDeduplicateFolderRules {
        ResolvedDeduplicateFolderRules(protectedFolders: folders, preferredFolders: [], problems: problems)
    }

    /// Scans the four groups with no protection and returns a store in review.
    @MainActor
    private func scannedStore(
        protecting folders: [String] = [],
        snapshotStore: InMemoryDeduplicateReviewSnapshotStore = InMemoryDeduplicateReviewSnapshotStore(),
        debounce: UInt64 = 60_000_000_000
    ) async -> (store: DeduplicateSessionStore, engine: ProtectionTestEngine) {
        let engine = makeEngine(allGroups)
        let store = makeStore(engine: engine, snapshotStore: snapshotStore, debounce: debounce)
        store.startScan(configuration: configuration(protecting: folders))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        return (store, engine)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testProtectionMatcherIsBuiltOncePerRulesChange() async {
        let (store, _) = await scannedStore(protecting: [albums])
        XCTAssertTrue(store.isProtected(path: protectedA.path))
        let before = store.protectionBuildCount
        XCTAssertGreaterThan(before, 0)

        for _ in 0..<200 {
            XCTAssertTrue(store.isProtected(path: protectedA.path))
            XCTAssertFalse(store.isProtected(path: keeperA.path))
        }
        XCTAssertEqual(store.protectionBuildCount, before, "Repeated asks reuse one matcher")

        store.applyFolderRules(rules(protecting: [albums, "/dest/x"]))
        XCTAssertTrue(store.isProtected(path: keeperA.path), "A rules change is seen at once, never a stale matcher")
        XCTAssertTrue(store.isProtected(path: protectedA.path))
        let afterChange = store.protectionBuildCount
        XCTAssertEqual(afterChange, before + 1, "One build for the change")

        store.applyFolderRules(rules())
        XCTAssertFalse(store.isProtected(path: keeperA.path))
        XCTAssertFalse(store.isProtected(path: protectedA.path), "Removing protection is seen at once")
    }

    @MainActor
    private func pump(timeout: TimeInterval = 3, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    /// Lets queued tasks (such as a debounced save) run for `seconds`.
    @MainActor
    private func pumpFor(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    private func paths(_ plan: DeduplicationPlan) -> Set<String> {
        Set(plan.items.map(\.path))
    }

    // MARK: - Entry points

    // AGENTS-INVARIANT: 35
    @MainActor
    func testCurrentDeletionPlanExcludesProtectedPaths() async throws {
        let (store, _) = await scannedStore()
        XCTAssertTrue(protectedPaths.isSubset(of: paths(store.currentDeletionPlan())), "Without protection both copies are removable")

        store.applyFolderRules(rules(protecting: [albums]))

        let plan = store.currentDeletionPlan()
        XCTAssertTrue(paths(plan).isDisjoint(with: protectedPaths))
        XCTAssertEqual(paths(plan), [dupB.path, dupC.path])
        XCTAssertEqual(store.pendingDeleteCount, plan.count)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testReviewedDeletionPlanExcludesProtectedPaths() async throws {
        let (store, _) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        store.acceptSuggestions(in: .nearlyIdentical)
        XCTAssertTrue(protectedPaths.isSubset(of: paths(store.reviewedDeletionPlan())))

        store.applyFolderRules(rules(protecting: [albums]))

        let plan = store.reviewedDeletionPlan()
        XCTAssertTrue(paths(plan).isDisjoint(with: protectedPaths))
        XCTAssertEqual(paths(plan), [dupB.path, dupC.path])
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testPreparedCommitPlanExcludesProtectedPaths() async throws {
        let (store, _) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        let before = store.prepareReviewedCommitPlan()
        XCTAssertTrue(paths(before).contains(protectedA.path))

        store.applyFolderRules(rules(protecting: [albums]))

        XCTAssertNil(store.preparedCommitPlan, "A plan frozen before the rules changed is not kept")
        let after = store.prepareReviewedCommitPlan()
        XCTAssertTrue(paths(after).isDisjoint(with: protectedPaths))
        XCTAssertEqual(paths(after), [dupB.path, dupC.path])
        XCTAssertEqual(store.preparedCommitPlan, after)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testFreeBatchOfferExcludesProtectedPaths() async throws {
        let (store, _) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        let before = try XCTUnwrap(store.freeBatchOffer(remaining: 2))
        XCTAssertTrue(paths(before.plan).contains(protectedA.path), "Without protection the batch removes the Albums copies")

        store.applyFolderRules(rules(protecting: [albums]))

        XCTAssertNil(store.freeBatchOffer(remaining: 2), "Only the two unprotected files remain, and they fit")
        let after = try XCTUnwrap(store.freeBatchOffer(remaining: 1), "Two unprotected files still exceed one")
        XCTAssertTrue(paths(after.plan).isDisjoint(with: protectedPaths))
        XCTAssertEqual(after.plan.count, 1)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testPreparedFreeBatchPlanExcludesProtectedPaths() async throws {
        let (store, _) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        let before = try XCTUnwrap(store.prepareFreeBatchCommitPlan(remaining: 2))
        XCTAssertTrue(paths(before).contains(protectedA.path))

        store.applyFolderRules(rules(protecting: [albums]))

        XCTAssertNil(store.preparedCommitPlan, "A free batch frozen before the rules changed is not kept")
        XCTAssertNil(store.prepareFreeBatchCommitPlan(remaining: 2), "Only the two unprotected files remain, and they fit")
        let after = try XCTUnwrap(store.prepareFreeBatchCommitPlan(remaining: 1))
        XCTAssertTrue(paths(after).isDisjoint(with: protectedPaths))
        XCTAssertEqual(store.preparedCommitPlan, after)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testLaneSummariesCountOnlyUnprotectedFiles() async throws {
        let (store, _) = await scannedStore()
        XCTAssertEqual(store.laneSummaries[.identical]?.files, 4)
        XCTAssertEqual(store.laneSummaries[.identical]?.bytes, 220)
        XCTAssertEqual(store.laneSummaries[.nearlyIdentical]?.files, 1)
        XCTAssertEqual(store.laneSummaries[.nearlyIdentical]?.bytes, 70)

        store.applyFolderRules(rules(protecting: [albums]))

        // The protected copies are the keepers of their exact group, so only the other copy is counted.
        XCTAssertEqual(store.laneSummaries[.identical]?.files, 3, "The two Albums copies are no longer counted")
        XCTAssertEqual(store.laneSummaries[.identical]?.bytes, 120)
        XCTAssertEqual(store.laneSummaries[.nearlyIdentical]?.files, 0)
        XCTAssertEqual(store.laneSummaries[.nearlyIdentical]?.bytes, 0)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testAcceptSuggestionsNeverMarksAProtectedPathDelete() async throws {
        func assertKept(_ store: DeduplicateSessionStore, file: StaticString = #filePath, line: UInt = #line) {
            for path in protectedPaths {
                XCTAssertNotEqual(store.decisions.byPath[path], .delete, path, file: file, line: line)
            }
            XCTAssertTrue(paths(store.reviewedDeletionPlan()).isDisjoint(with: protectedPaths), file: file, line: line)
        }

        let (perGroup, _) = await scannedStore()
        perGroup.applyFolderRules(rules(protecting: [albums]))
        perGroup.acceptSuggestionsForCluster(groupA)
        perGroup.acceptSuggestionsForCluster(groupN)
        assertKept(perGroup)
        XCTAssertEqual(perGroup.suggestedDecision(for: protectedA, in: groupA), .keep)
        XCTAssertEqual(perGroup.suggestedDecision(for: keeperA, in: groupA), .delete, "The protected copy is the keeper")
        XCTAssertEqual(perGroup.suggestedDecision(for: protectedN, in: groupN), .keep)

        let (byLane, _) = await scannedStore()
        byLane.applyFolderRules(rules(protecting: [albums]))
        byLane.acceptSuggestions(in: .identical)
        byLane.acceptSuggestions(in: .nearlyIdentical)
        assertKept(byLane)

        let (byList, _) = await scannedStore()
        byList.applyFolderRules(rules(protecting: [albums]))
        byList.acceptSuggestions(forClusters: [groupA, groupN])
        assertKept(byList)
    }

    // MARK: - Setters

    // AGENTS-INVARIANT: 35
    @MainActor
    func testSetDecisionDeleteOnAProtectedPathIsIgnored() {
        // Synchronous on purpose: UndoManager inside an async XCTest method crashes the task allocator.
        let snapshotStore = InMemoryDeduplicateReviewSnapshotStore()
        let engine = makeEngine(allGroups)
        let store = makeStore(engine: engine, snapshotStore: snapshotStore, debounce: 20_000_000)
        store.startScan(configuration: configuration(protecting: [albums]))
        XCTAssertTrue(pump { store.status == .readyToReview })
        let undoManager = UndoManager()
        store.undoManager = undoManager
        let approvedBefore = store.approvedClusterIDs

        store.setDecision(.delete, forPath: protectedA.path)

        XCTAssertEqual(store.decisions.byPath[protectedA.path], .keep)
        XCTAssertEqual(store.approvedClusterIDs, approvedBefore)
        XCTAssertFalse(undoManager.canUndo, "An ignored action leaves no undo entry")
        pumpFor(0.2)
        XCTAssertEqual(snapshotStore.saves.count, 0, "An ignored action schedules no save")

        // An unprotected path is unaffected.
        store.setDecision(.delete, forPath: keeperA.path)
        XCTAssertEqual(store.decisions.byPath[keeperA.path], .delete)
        XCTAssertTrue(undoManager.canUndo)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testDeleteAllInClusterKeepsProtectedMembers() async throws {
        let (store, _) = await scannedStore()
        store.applyFolderRules(rules(protecting: [albums]))

        store.deleteAllInCluster(groupA)
        store.deleteAllInCluster(groupN)

        XCTAssertEqual(store.decisions.byPath[protectedA.path], .keep)
        XCTAssertEqual(store.decisions.byPath[protectedA2.path], .keep)
        XCTAssertEqual(store.decisions.byPath[keeperA.path], .delete)
        XCTAssertEqual(store.decisions.byPath[protectedN.path], .keep)
        XCTAssertEqual(store.decisions.byPath[keeperN.path], .delete)
        XCTAssertTrue(paths(store.reviewedDeletionPlan()).isDisjoint(with: protectedPaths))
    }

    @MainActor
    func testKeepAllStillWorksOnProtectedMembers() async throws {
        let (store, _) = await scannedStore()
        store.applyFolderRules(rules(protecting: [albums]))

        store.keepAllInCluster(groupA)
        store.setDecision(.keep, forPath: protectedN.path)

        XCTAssertEqual(store.decisions.byPath[protectedA.path], .keep)
        XCTAssertEqual(store.decisions.byPath[keeperA.path], .keep)
        XCTAssertEqual(store.decisions.byPath[protectedN.path], .keep)
        XCTAssertTrue(store.approvedClusterIDs.contains(groupA.id))
        XCTAssertTrue(store.approvedClusterIDs.contains(groupN.id))
        XCTAssertTrue(paths(store.reviewedDeletionPlan()).isEmpty)
    }

    // MARK: - Changing protection

    // AGENTS-INVARIANT: 35
    @MainActor
    func testApplyingFolderRulesAfterAScanChangesThePlanWithoutARescan() async throws {
        // A unit whose partner is protected: the partner has no decision of its own, so the plan
        // built from the new protection keeps it, and the review now reads the still as Keep too.
        let still = PhotoCandidate(
            path: "/dest/x/IMG.HEIC", size: 100, modificationTime: 0,
            isLivePhotoStill: true, pairedPath: "/dest/Albums/IMG.MOV"
        )
        let other = PhotoCandidate(
            path: "/dest/x/OTHER.HEIC", size: 50, modificationTime: 0, qualityScore: 0.9,
            isLivePhotoStill: true, pairedPath: "/dest/x/OTHER.MOV"
        )
        let burst = DuplicateCluster(
            kind: .burst,
            members: [still, other],
            suggestedKeeperIDs: [other.path],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .burst))
        )
        let engine = makeEngine([burst])
        let store = makeStore(engine: engine)
        store.startScan(configuration: configuration())
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        XCTAssertEqual(paths(store.currentDeletionPlan()), [still.path, "/dest/Albums/IMG.MOV"])

        store.applyFolderRules(rules(protecting: [albums]))

        XCTAssertTrue(store.currentDeletionPlan().items.isEmpty, "The still stays with its protected partner")
        XCTAssertEqual(store.status, .readyToReview)
        XCTAssertEqual(engine.scanCount, 1, "No rescan")
        XCTAssertEqual(store.clusters.count, 1)
        XCTAssertTrue(store.isProtected(path: "/dest/Albums/IMG.MOV"))
        XCTAssertFalse(store.isProtected(path: still.path))

        // Like any reconciled choice, the Keep stays when protection is removed (nothing brings a
        // Delete back on its own); choosing Delete again does.
        store.applyFolderRules(rules())
        XCTAssertEqual(store.decisions.byPath[still.path], .keep)
        XCTAssertTrue(store.currentDeletionPlan().items.isEmpty)
        store.setDecision(.delete, forPath: still.path)
        XCTAssertEqual(paths(store.currentDeletionPlan()), [still.path, "/dest/Albums/IMG.MOV"])
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testApplyingFolderRulesReconcilesSavedDeleteChoicesToKeep() async throws {
        let snapshotStore = InMemoryDeduplicateReviewSnapshotStore()
        let (store, _) = await scannedStore(snapshotStore: snapshotStore, debounce: 20_000_000)
        store.setDecision(.delete, forPath: protectedA.path)
        let saved = await waitForCondition { snapshotStore.saves.count == 1 }
        XCTAssertTrue(saved)
        let approvedBefore = store.approvedClusterIDs
        XCTAssertEqual(approvedBefore, [groupA.id])

        store.applyFolderRules(rules(protecting: [albums]))

        XCTAssertEqual(store.decisions.byPath[protectedA.path], .keep)
        XCTAssertEqual(store.decisions.byPath[protectedN.path], .keep)
        XCTAssertEqual(store.decisions.byPath[keeperA.path], .keep, "An unprotected choice is not touched")
        XCTAssertEqual(store.approvedClusterIDs, approvedBefore, "Approvals are left as they are")
        let savedAgain = await waitForCondition { snapshotStore.saves.count == 2 }
        XCTAssertTrue(savedAgain, "The reconciled review is saved")
        let latest = try XCTUnwrap(snapshotStore.saves.last)
        XCTAssertEqual(latest.decisions.first { $0.path == protectedA.path }?.decision, .keep)
    }

    // AGENTS-INVARIANT: 29
    // AGENTS-INVARIANT: 35
    @MainActor
    func testRestoredDeleteOnANewlyProtectedPathIsReconciledToKeep() async throws {
        let engine = makeEngine(allGroups)
        let snapshotStore = InMemoryDeduplicateReviewSnapshotStore()
        // The person marked the Albums copy Delete and approved group A before the folder was protected.
        snapshotStore.preload(DeduplicateReviewRestorer.capture(
            folderPath: root,
            savedAt: fixedNow,
            configuration: configuration(),
            decisions: DedupeDecisions(byPath: [keeperA.path: .keep, protectedA.path: .delete, protectedA2.path: .delete]),
            approvedClusterIDs: [groupA.id],
            clusters: [groupA],
            scanSnapshot: engine.summary.scanSnapshot,
            focusClusterID: groupA.id
        ))
        let store = makeStore(engine: engine, snapshotStore: snapshotStore)

        store.startScan(configuration: configuration(protecting: [albums]))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)

        let restoration = try XCTUnwrap(store.restoredReview)
        XCTAssertEqual(restoration.restoredDecisionCount, 3, "The saved choices were restored")
        XCTAssertEqual(store.approvedClusterIDs, [groupA.id])
        XCTAssertEqual(store.decisions.byPath[protectedA.path], .keep, "and the protected Delete reconciled to Keep")
        XCTAssertEqual(store.decisions.byPath[protectedA2.path], .keep)
        XCTAssertEqual(store.decisions.byPath[keeperA.path], .keep)
        // INV-29: restoring builds no plan and commits nothing.
        XCTAssertNil(store.preparedCommitPlan)
        XCTAssertEqual(store.freeBatchOfferComputationCount, 0)
        XCTAssertEqual(engine.commitCount, 0)
        XCTAssertTrue(snapshotStore.removals.isEmpty)
    }

    @MainActor
    // AGENTS-INVARIANT: 35
    func testProtectingAFolderRegistersNoUndoThatCouldBringBackDeletes() {
        // Synchronous on purpose: UndoManager inside an async XCTest method crashes the task allocator.
        let engine = makeEngine(allGroups)
        let store = makeStore(engine: engine)
        store.startScan(configuration: configuration())
        XCTAssertTrue(pump { store.status == .readyToReview })
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        store.undoManager = undoManager
        XCTAssertEqual(store.decisions.byPath[protectedA.path], .delete)
        XCTAssertEqual(store.decisions.byPath[protectedN.path], .delete)

        undoManager.beginUndoGrouping()
        store.applyFolderRules(rules(protecting: [albums]))
        undoManager.endUndoGrouping()

        XCTAssertEqual(store.decisions.byPath[protectedA.path], .keep)
        XCTAssertEqual(store.decisions.byPath[protectedN.path], .keep)
        // The folder stays protected, so there is no step that could put Delete back on its files
        // (decisions follow the rule, D-PRF-139).
        XCTAssertEqual(undoManager.levelsOfUndo, 0, "Protecting a folder is not an undo step")
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testUndoNeverBringsBackADeleteOnAProtectedFile() {
        let engine = makeEngine(allGroups)
        let store = makeStore(engine: engine)
        store.startScan(configuration: configuration())
        XCTAssertTrue(pump { store.status == .readyToReview })
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        store.undoManager = undoManager
        XCTAssertEqual(store.decisions.byPath[protectedA.path], .delete)

        // An ordinary choice made before the folder is protected: its undo step holds a snapshot
        // in which the (soon protected) file is still marked Delete.
        undoManager.beginUndoGrouping()
        store.setDecision(.keep, forPath: dupB.path)
        undoManager.endUndoGrouping()
        XCTAssertTrue(undoManager.canUndo)

        store.applyFolderRules(rules(protecting: [albums]))
        XCTAssertEqual(store.decisions.byPath[protectedA.path], .keep)

        undoManager.undo()
        XCTAssertEqual(store.decisions.byPath[dupB.path], .delete, "The ordinary choice is undone")
        XCTAssertEqual(store.decisions.byPath[protectedA.path], .keep, "A protected file is never put back to Delete")
        XCTAssertEqual(store.decisions.byPath[protectedN.path], .keep)
        XCTAssertTrue(paths(store.reviewedDeletionPlan()).isDisjoint(with: protectedPaths))

        undoManager.redo()
        XCTAssertEqual(store.decisions.byPath[dupB.path], .keep)
        XCTAssertEqual(store.decisions.byPath[protectedA.path], .keep)
    }

    @MainActor
    func testRemovingProtectionRestoresTheUnprotectedPlan() async throws {
        let (store, _) = await scannedStore()
        store.acceptSuggestions(in: .nearlyIdentical)
        store.applyFolderRules(rules(protecting: [albums]))
        XCTAssertTrue(store.isProtected(path: protectedN.path))
        XCTAssertTrue(paths(store.reviewedDeletionPlan()).isEmpty)
        XCTAssertEqual(store.laneSummaries[.nearlyIdentical]?.files, 0)

        store.applyFolderRules(rules())

        XCTAssertNil(store.protectionBlock)
        XCTAssertFalse(store.isProtected(path: protectedN.path))
        // The earlier Keep is the person's visible state; nothing brings Delete back on its own.
        XCTAssertEqual(store.decisions.byPath[protectedN.path], .keep)
        // But protection no longer shapes anything: a Delete is accepted and planned again.
        store.setDecision(.delete, forPath: protectedN.path)
        XCTAssertEqual(store.decisions.byPath[protectedN.path], .delete)
        XCTAssertTrue(paths(store.reviewedDeletionPlan()).contains(protectedN.path))
        XCTAssertEqual(store.laneSummaries[.identical]?.bytes, 220, "Lane summaries are unprotected again")
    }

    @MainActor
    func testIsProtectedHonorsTheScanConfigurationWithoutApplyingRules() async throws {
        let (store, _) = await scannedStore(protecting: [albums])

        XCTAssertTrue(store.isProtected(path: protectedA.path))
        XCTAssertFalse(store.isProtected(path: keeperA.path))
        XCTAssertEqual(store.decisions.byPath[protectedA.path], .keep)
        XCTAssertTrue(paths(store.currentDeletionPlan()).isDisjoint(with: protectedPaths))
    }

    // MARK: - Fail closed

    @MainActor
    private func assertEveryPlanIsEmptyAndCommitRefused(
        _ store: DeduplicateSessionStore,
        engine: ProtectionTestEngine,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertNotNil(store.protectionBlock, file: file, line: line)
        XCTAssertTrue(store.currentDeletionPlan().items.isEmpty, file: file, line: line)
        XCTAssertEqual(store.pendingDeleteCount, 0, file: file, line: line)
        XCTAssertTrue(store.reviewedDeletionPlan().items.isEmpty, file: file, line: line)
        XCTAssertTrue(store.prepareReviewedCommitPlan().items.isEmpty, file: file, line: line)
        XCTAssertNil(store.freeBatchOffer(remaining: 1), file: file, line: line)
        XCTAssertNil(store.prepareFreeBatchCommitPlan(remaining: 1), file: file, line: line)

        store.commitReviewed(configuration: configuration(protecting: [albums]))

        XCTAssertEqual(store.status, .readyToReview, "A refused commit leaves the review as it was", file: file, line: line)
        XCTAssertEqual(engine.commitCount, 0, file: file, line: line)
        XCTAssertNil(store.commitSummary, file: file, line: line)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testUnreadableListEmptiesEveryPlanAndRefusesCommit() async throws {
        let (store, engine) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        XCTAssertFalse(store.reviewedDeletionPlan().items.isEmpty)

        store.applyFolderRules(rules(problems: [.unreadable]))

        XCTAssertEqual(store.protectionBlock?.problems, [.unreadable])
        assertEveryPlanIsEmptyAndCommitRefused(store, engine: engine)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testUnreachableRootEmptiesEveryPlanAndRefusesCommit() async throws {
        let (store, engine) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        XCTAssertFalse(store.reviewedDeletionPlan().items.isEmpty)

        store.applyFolderRules(rules(problems: [.rootUnreachable]))

        XCTAssertEqual(store.protectionBlock?.problems, [.rootUnreachable])
        assertEveryPlanIsEmptyAndCommitRefused(store, engine: engine)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testMissingProtectedFolderEmptiesEveryPlanAndRefusesCommit() async throws {
        let (store, engine) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        XCTAssertFalse(store.reviewedDeletionPlan().items.isEmpty)

        store.applyFolderRules(rules(
            protecting: [albums],
            problems: [.protectedFolderMissing(relativePath: "Albums")]
        ))

        XCTAssertEqual(store.protectionBlock?.problems, [.protectedFolderMissing(relativePath: "Albums")])
        XCTAssertTrue(store.isProtected(path: protectedA.path), "The missing folder still protects its path")
        assertEveryPlanIsEmptyAndCommitRefused(store, engine: engine)
        // Lane summaries stay computable and count only unprotected files.
        XCTAssertEqual(store.laneSummaries[.nearlyIdentical]?.files, 0)
        XCTAssertEqual(store.laneSummaries[.nearlyIdentical]?.bytes, 0)
    }

    @MainActor
    func testBlockClearsWhenTheProblemIsResolved() async throws {
        let (store, engine) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        store.applyFolderRules(rules(
            protecting: [albums],
            problems: [.protectedFolderUnavailable(relativePath: "Albums")]
        ))
        XCTAssertNotNil(store.protectionBlock)
        XCTAssertTrue(store.reviewedDeletionPlan().items.isEmpty)

        store.applyFolderRules(rules(protecting: [albums]))

        XCTAssertNil(store.protectionBlock)
        XCTAssertEqual(paths(store.reviewedDeletionPlan()), [dupB.path, dupC.path])
        XCTAssertNotNil(store.freeBatchOffer(remaining: 1))

        store.commitReviewed(configuration: configuration(protecting: [albums]))
        XCTAssertEqual(engine.commitCount, 1)
        let finished = await waitForCondition { store.status == .completed }
        XCTAssertTrue(finished)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testCommitUsesTheAppliedProtectionNotTheConfigurationPassedIn() async throws {
        let (store, engine) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        store.acceptSuggestions(in: .nearlyIdentical)
        store.applyFolderRules(rules(protecting: [albums]))

        // A stale caller passes a configuration that does not carry the protection.
        store.commitReviewed(configuration: configuration())

        XCTAssertEqual(engine.commitCount, 1)
        XCTAssertEqual(engine.commitConfigurations.first?.protectedFolders, [albums])
        let plan = try XCTUnwrap(engine.commitPlans.first)
        XCTAssertTrue(paths(plan).isDisjoint(with: protectedPaths))
        XCTAssertFalse(plan.items.isEmpty)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testChangedFolderRulesAfterConfirmationAbortTheCommitAndKeepTheReview() async throws {
        let (store, engine) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        let confirmed = store.prepareReviewedCommitPlan()
        XCTAssertTrue(paths(confirmed).contains(protectedA.path))
        let reviewedBefore = store.reviewedClusters.map(\.id)

        // The person confirmed `confirmed`; then the list changes (the app came back to the front).
        store.applyFolderRules(rules(protecting: [albums]))
        XCTAssertTrue(store.confirmedPlanWasInvalidated)

        let started = store.commitReviewed(configuration: configuration())
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertFalse(started)
        XCTAssertEqual(engine.commitCount, 0, "The executor is never called with a plan nobody confirmed")
        XCTAssertEqual(store.status, .readyToReview, "The review stays open")
        XCTAssertEqual(store.reviewedClusters.map(\.id), reviewedBefore, "Approvals are kept")
        XCTAssertNil(store.preparedCommitPlan, "The confirmed plan is not silently replaced by a new one")
        XCTAssertNil(store.commitSummary)

        // Confirming again, against the new plan, commits exactly that plan.
        let reconfirmed = store.prepareReviewedCommitPlan()
        XCTAssertFalse(store.confirmedPlanWasInvalidated)
        XCTAssertTrue(paths(reconfirmed).isDisjoint(with: protectedPaths))
        XCTAssertTrue(store.commitReviewed(configuration: configuration()))
        XCTAssertEqual(engine.commitCount, 1)
        XCTAssertEqual(engine.commitPlans.first, reconfirmed)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testConfirmedFreeBatchIsNeverQuietlyReplacedWhenTheListChanges() async throws {
        let (store, engine) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        let batch = try XCTUnwrap(store.prepareFreeBatchCommitPlan(remaining: 2))
        XCTAssertEqual(batch.count, 2)

        store.applyFolderRules(rules(protecting: [albums]))
        XCTAssertFalse(store.commitReviewed(configuration: configuration()))

        XCTAssertEqual(engine.commitCount, 0)
        XCTAssertEqual(store.status, .readyToReview)
        XCTAssertNil(store.preparedCommitPlan)
        XCTAssertNil(store.freeBatchDeferredFileCount, "A discarded free batch leaves no deferred count behind")
    }

    @MainActor
    func testCancellingTheConfirmationClearsTheInvalidation() async throws {
        let (store, engine) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        store.prepareReviewedCommitPlan()
        store.applyFolderRules(rules(protecting: [albums]))
        XCTAssertTrue(store.confirmedPlanWasInvalidated)

        store.discardPreparedCommitPlan()

        XCTAssertFalse(store.confirmedPlanWasInvalidated, "Nothing is pending confirmation any more")
        XCTAssertTrue(store.commitReviewed(configuration: configuration()))
        XCTAssertEqual(engine.commitCount, 1)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testEngineRefusalOfAProtectedPlanReturnsToThePausedReviewNotAFailure() async throws {
        let (store, engine) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        let reviewed = store.reviewedClusters.map(\.id)
        let decisionsBefore = store.decisions
        let refusal = DeduplicateProtectionRefusal(itemCount: 1)
        engine.commitThrows = refusal

        let started = store.commitReviewed(configuration: configuration())

        XCTAssertFalse(started)
        XCTAssertEqual(engine.commitCount, 1, "The engine was asked, and refused")
        XCTAssertEqual(store.status, .idle, "A refusal is not a failure")
        XCTAssertFalse(store.clusters.isEmpty, "The groups are kept")
        XCTAssertEqual(store.reviewedClusters.map(\.id), reviewed, "Approvals are kept")
        XCTAssertEqual(store.decisions, decisionsBefore)
        XCTAssertTrue(store.hasPausedReview, "The review can be resumed")
        XCTAssertEqual(store.lastErrorMessage, refusal.errorDescription, "The reason is available to show")
        XCTAssertNil(store.commitSummary)

        store.resumePausedReview()
        XCTAssertEqual(store.status, .readyToReview)
        XCTAssertEqual(store.reviewedClusters.map(\.id), reviewed)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testRefusalDeliveredThroughTheCommitStreamAlsoReturnsToThePausedReview() async throws {
        let (store, engine) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        engine.commitStreamFails = DeduplicateProtectionRefusal(itemCount: 2)

        XCTAssertTrue(store.commitReviewed(configuration: configuration()), "The stream started; it then refused")
        let settled = await waitForCondition { store.status != .committing }
        XCTAssertTrue(settled)

        XCTAssertEqual(store.status, .idle)
        XCTAssertTrue(store.hasPausedReview)
        XCTAssertFalse(store.clusters.isEmpty)
        XCTAssertEqual(store.lastErrorMessage, DeduplicateProtectionRefusal(itemCount: 2).errorDescription)
    }

    @MainActor
    func testOtherCommitErrorsStillFail() async throws {
        let (store, engine) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        engine.commitThrows = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "boom"])

        store.commitReviewed(configuration: configuration())

        XCTAssertEqual(store.status, .failed("boom"), "Only a protection refusal returns to the review")
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testCommitReviewedWithABlockStartsNoCommit() async throws {
        let (store, engine) = await scannedStore()
        store.acceptSuggestions(in: .identical)
        store.applyFolderRules(rules(protecting: [albums], problems: [.unreadable]))
        let statusBefore = store.status

        store.commitReviewed(configuration: configuration(protecting: [albums]))
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(engine.commitCount, 0, "The engine is never asked to commit")
        XCTAssertEqual(store.status, statusBefore)
        XCTAssertNil(store.commitSummary)
        XCTAssertNil(store.preparedCommitPlan)
    }

    @MainActor
    func testRulesChangeDuringACommitDoesNotAlterTheRunningCommit() async throws {
        let (store, engine) = await scannedStore()
        engine.holdsCommitOpen = true
        store.acceptSuggestions(in: .identical)
        let planAtStart = store.reviewedDeletionPlan()
        XCTAssertTrue(paths(planAtStart).contains(protectedA.path))

        store.commitReviewed(configuration: configuration())
        XCTAssertEqual(store.status, .committing)
        XCTAssertEqual(engine.commitCount, 1)

        store.applyFolderRules(rules(protecting: [albums], problems: [.unreadable]))

        // Nothing changes while the commit runs: not the block, not the protection, not the plan it holds.
        XCTAssertEqual(store.status, .committing)
        XCTAssertNil(store.protectionBlock)
        XCTAssertFalse(store.isProtected(path: protectedA.path))
        XCTAssertEqual(engine.commitPlans.first, planAtStart)
        XCTAssertEqual(engine.commitConfigurations.first?.protectedFolders, [])

        engine.finishHeldCommit()
        let finished = await waitForCondition { store.status == .completed }
        XCTAssertTrue(finished)

        // The change lands after the commit finishes.
        XCTAssertEqual(store.protectionBlock?.problems, [.unreadable])
        XCTAssertTrue(store.isProtected(path: protectedA.path))
        XCTAssertEqual(engine.commitCount, 1)
        XCTAssertTrue(store.reviewedDeletionPlan().items.isEmpty)
    }

    // MARK: - Members kept because a partner or sidecar is protected

    /// Group P: a Live Photo still whose movie sits in the protected folder. Group S: a copy whose
    /// sidecar sits there. Group H: a copy that shares its (unprotected) sidecar with a protected
    /// owner: the planner keeps that sidecar but not the copy, so the copy stays deletable. None of
    /// the copies is itself in a protected folder.
    private struct PartnerFixture {
        let keeperP = PhotoCandidate(path: "/dest/x/p-keep.heic", size: 10, modificationTime: 0)
        let copyP = PhotoCandidate(
            path: "/dest/x/p-copy.heic", size: 10, modificationTime: 0,
            isLivePhotoStill: true, pairedPath: "/dest/Albums/p-copy.mov"
        )
        let keeperS = PhotoCandidate(path: "/dest/x/s-keep.jpg", size: 10, modificationTime: 0)
        let copyS = PhotoCandidate(
            path: "/dest/x/s-copy.jpg", size: 10, modificationTime: 0, sidecarPaths: ["/dest/Albums/s-copy.xmp"]
        )
        let keeperH = PhotoCandidate(path: "/dest/x/h-keep.jpg", size: 10, modificationTime: 0)
        let copyH = PhotoCandidate(
            path: "/dest/x/h-copy.jpg", size: 10, modificationTime: 0, sidecarPaths: ["/dest/x/h.xmp"]
        )
        let ownerH = PhotoCandidate(
            path: "/dest/Albums/h-owner.jpg", size: 10, modificationTime: 0, sidecarPaths: ["/dest/x/h.xmp"]
        )
        var forcedKeeps: [PhotoCandidate] { [copyP, copyS] }
    }

    @MainActor
    private func partnerStore(
        protecting folders: [String]
    ) -> (store: DeduplicateSessionStore, fixture: PartnerFixture, clusters: [DuplicateCluster]) {
        let f = PartnerFixture()
        let clusters = [
            cluster(kind: .exactDuplicate, members: [f.keeperP, f.copyP]),
            cluster(kind: .exactDuplicate, members: [f.keeperS, f.copyS]),
            cluster(kind: .exactDuplicate, members: [f.keeperH, f.copyH, f.ownerH]),
        ]
        var identities: [String: FileIdentity] = [:]
        for cluster in clusters {
            for member in cluster.members {
                identities[member.path] = FileIdentity(size: member.size, digest: "exact-\(cluster.id.uuidString)")
            }
        }
        let scanSnapshot = DeduplicateScanSnapshot(
            identitiesByPath: identities,
            sidecarOwners: ["/dest/x/h.xmp": [f.copyH.path, f.ownerH.path]]
        )
        let engine = ProtectionTestEngine(clusters: clusters, summary: DeduplicateSummary(scanSnapshot: scanSnapshot))
        let store = makeStore(engine: engine)
        store.startScan(configuration: configuration(protecting: folders))
        XCTAssertTrue(pump { store.status == .readyToReview })
        return (store, f, clusters)
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testMembersKeptBecauseAPartnerOrSidecarIsProtectedReadAsProtected() {
        let (store, f, clusters) = partnerStore(protecting: [albums])

        for member in f.forcedKeeps {
            XCTAssertTrue(store.isKeptByProtection(path: member.path), member.path)
            XCTAssertFalse(store.isProtected(path: member.path), "Not itself inside a protected folder: \(member.path)")
            XCTAssertEqual(store.decisions.byPath[member.path], .keep, member.path)
        }
        XCTAssertTrue(store.isKeptByProtection(path: f.ownerH.path), "The protected owner itself")
        XCTAssertFalse(store.isKeptByProtection(path: f.copyH.path), "Only its shared sidecar survives, the copy does not")
        XCTAssertFalse(store.isKeptByProtection(path: f.keeperP.path))
        XCTAssertFalse(store.isKeptByProtection(path: f.keeperS.path))

        // The set is the planner's own: nothing the review calls kept is in the plan.
        let snapshot = store.summary?.scanSnapshot ?? DeduplicateScanSnapshot()
        let planned = DeduplicationPlanner.protectedKeepPaths(
            in: clusters, configuration: configuration(protecting: [albums]), snapshot: snapshot
        )
        XCTAssertEqual(planned, Set(f.forcedKeeps.map(\.path) + [f.ownerH.path]))
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testDeleteIsRefusedOnAMemberKeptBecauseAPartnerOrSidecarIsProtected() {
        let (store, f, clusters) = partnerStore(protecting: [albums])

        for member in f.forcedKeeps {
            store.setDecision(.delete, forPath: member.path)
            XCTAssertEqual(store.decisions.byPath[member.path], .keep, "Delete is refused: \(member.path)")
        }
        for cluster in clusters {
            store.deleteAllInCluster(cluster)
        }
        for member in f.forcedKeeps {
            XCTAssertEqual(store.decisions.byPath[member.path], .keep, "Delete All keeps it: \(member.path)")
        }
        XCTAssertEqual(store.decisions.byPath[f.keeperP.path], .delete, "An ordinary member is still deletable")
        store.setDecision(.delete, forPath: f.copyH.path)
        XCTAssertEqual(store.decisions.byPath[f.copyH.path], .delete, "A copy that only shares a sidecar is deletable")
        XCTAssertTrue(paths(store.reviewedDeletionPlan()).isDisjoint(with: f.forcedKeeps.map(\.path)))
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testApplyingRulesReconcilesDeletesOnMembersKeptBecauseAPartnerIsProtected() {
        let (store, f, _) = partnerStore(protecting: [])
        for member in f.forcedKeeps {
            XCTAssertEqual(store.decisions.byPath[member.path], .delete, "Unprotected, the copy is a suggested Delete")
        }

        store.applyFolderRules(rules(protecting: [albums]))

        for member in f.forcedKeeps {
            XCTAssertEqual(store.decisions.byPath[member.path], .keep, "Reads Keep once its partner is protected: \(member.path)")
        }
        XCTAssertEqual(store.decisions.byPath[f.copyH.path], .delete, "A copy that only shares a sidecar is unaffected")
    }

    // MARK: - Keeper star

    @MainActor
    func testIsSuggestedKeeperIsTheProtectedMemberOfAnExactGroupWithOne() {
        // No scan has started: the applied rules alone decide.
        let store = makeStore(engine: makeEngine([]))
        store.applyFolderRules(rules(protecting: [albums]))

        XCTAssertTrue(store.isSuggestedKeeper(protectedA, in: groupA))
        XCTAssertFalse(store.isSuggestedKeeper(keeperA, in: groupA), "The clusterer's pick gives way to the protected copy")

        XCTAssertTrue(store.isSuggestedKeeper(protectedA2, in: groupA), "Every protected copy is a keeper")
    }

    @MainActor
    func testIsSuggestedKeeperFollowsTheClustererOtherwise() {
        let store = makeStore(engine: makeEngine([]))
        store.applyFolderRules(rules(protecting: [albums]))

        // A near-duplicate group is never re-ranked.
        XCTAssertTrue(store.isSuggestedKeeper(keeperN, in: groupN))
        XCTAssertFalse(store.isSuggestedKeeper(protectedN, in: groupN))
        // Neither is an exact group that is not automatically eligible.
        let review = cluster(kind: .exactDuplicate, members: [keeperA, protectedA], confidence: .medium)
        XCTAssertTrue(store.isSuggestedKeeper(keeperA, in: review))
        XCTAssertFalse(store.isSuggestedKeeper(protectedA, in: review))
        // Nor an exact group with no protected copy.
        XCTAssertTrue(store.isSuggestedKeeper(keeperB, in: groupB))
        XCTAssertFalse(store.isSuggestedKeeper(dupB, in: groupB))

        // With no protection at all, every group follows the clusterer.
        store.applyFolderRules(rules())
        XCTAssertTrue(store.isSuggestedKeeper(keeperA, in: groupA))
        XCTAssertFalse(store.isSuggestedKeeper(protectedA, in: groupA))
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testApplyingFolderRulesForDifferentRootNeverClearsActiveReviewProtectionOrBlock() async {
        let (store, _) = await scannedStore(protecting: [albums])
        store.applyFolderRules(
            rules(protecting: [albums], problems: [.unreadable]),
            forRoot: root
        )
        XCTAssertTrue(store.isProtected(path: protectedA.path))
        XCTAssertNotNil(store.protectionBlock)

        // Rules resolved for an unrelated destination must be ignored on this live review.
        store.applyFolderRules(rules(), forRoot: "/other-destination")

        XCTAssertTrue(
            store.isProtected(path: protectedA.path),
            "Another folder's empty rules must never clear protection on the active review"
        )
        XCTAssertNotNil(
            store.protectionBlock,
            "Another folder's clean rules must never clear an active protection block"
        )
    }

    /// A cancelled or finished scan leaves the old folder as the store's scan root, so rules read
    /// for the next folder before its scan starts are ignored. The scan must install its own
    /// folder's rules, or a broken list in the new folder never blocks removal.
    // AGENTS-INVARIANT: 35
    @MainActor
    func testANewScanCarriesItsOwnFolderRulesAfterAScanOfAnotherFolder() async {
        let (store, _) = await scannedStore()
        store.cancel()
        XCTAssertNil(store.protectionBlock)
        let newRoot = "/other-destination"
        let broken = rules(problems: [.unreadable])

        // What the app does before a scan: read the new folder's list and hand it over.
        store.applyFolderRules(broken, forRoot: newRoot)
        store.startScan(
            configuration: DeduplicateConfiguration(
                destinationPath: newRoot,
                treatRawJpegPairsAsUnit: true,
                treatLivePhotoPairsAsUnit: true
            ),
            folderRules: broken
        )
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)

        XCTAssertEqual(store.protectionBlock?.problems, [.unreadable], "the new folder's broken list blocks removal")
        store.acceptSuggestions(in: .identical)
        XCTAssertFalse(store.commitReviewed(configuration: configuration()))
    }

    /// During a commit, rules for the folder under review wait for it to finish. Rules read for
    /// another folder meanwhile must not replace them, or the review's newer protection is lost.
    // AGENTS-INVARIANT: 35
    @MainActor
    func testAnotherFolderRulesDuringACommitDoNotReplaceTheQueuedUpdate() async throws {
        let (store, engine) = await scannedStore()
        engine.holdsCommitOpen = true
        store.acceptSuggestions(in: .identical)
        store.commitReviewed(configuration: configuration())
        XCTAssertEqual(store.status, .committing)

        store.applyFolderRules(rules(protecting: [albums], problems: [.unreadable]), forRoot: root)
        store.applyFolderRules(rules(), forRoot: "/other-destination")

        engine.finishHeldCommit()
        let finished = await waitForCondition { store.status == .completed }
        XCTAssertTrue(finished)
        XCTAssertEqual(store.protectionBlock?.problems, [.unreadable])
        XCTAssertTrue(store.isProtected(path: protectedA.path))
    }

    /// The reverse of the case above: the previous folder's block and protection never carry into a
    /// scan of a folder whose list is fine, so that folder is not paused for another folder's list.
    // AGENTS-INVARIANT: 35
    @MainActor
    func testANewScanDropsThePreviousFoldersBlockAndProtection() async {
        let (store, _) = await scannedStore()
        store.applyFolderRules(rules(protecting: [albums], problems: [.unreadable]), forRoot: root)
        XCTAssertNotNil(store.protectionBlock)
        store.cancel()

        let newRoot = "/other-destination"
        store.startScan(
            configuration: DeduplicateConfiguration(
                destinationPath: newRoot,
                treatRawJpegPairsAsUnit: true,
                treatLivePhotoPairsAsUnit: true
            ),
            folderRules: rules()
        )
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)

        XCTAssertNil(store.protectionBlock, "the new folder's clean list does not pause removal")
        XCTAssertFalse(store.isProtected(path: protectedA.path), "the old folder's protected folders do not apply")
        XCTAssertEqual(store.currentAppliedProtectedFolders, [])
    }

    /// Without `folderRules` (older callers), a scan keeps the rules already applied: nothing is loosened.
    // AGENTS-INVARIANT: 35
    @MainActor
    func testAScanWithoutFolderRulesKeepsTheAppliedRules() async {
        let engine = makeEngine(allGroups)
        let store = makeStore(engine: engine)
        store.applyFolderRules(rules(protecting: [albums], problems: [.unreadable]))
        store.startScan(configuration: configuration(protecting: [albums]))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)

        XCTAssertEqual(store.protectionBlock?.problems, [.unreadable])
        XCTAssertTrue(store.isProtected(path: protectedA.path))
    }

    /// Rules for the folder under review that arrive one after another during a commit: the latest
    /// one is applied when the commit finishes.
    // AGENTS-INVARIANT: 35
    @MainActor
    func testTheLatestRulesForTheReviewedFolderDuringACommitWin() async throws {
        let (store, engine) = await scannedStore()
        engine.holdsCommitOpen = true
        store.acceptSuggestions(in: .identical)
        store.commitReviewed(configuration: configuration())
        XCTAssertEqual(store.status, .committing)

        store.applyFolderRules(rules(problems: [.unreadable]), forRoot: root)
        store.applyFolderRules(rules(protecting: [albums]), forRoot: root)

        engine.finishHeldCommit()
        let finished = await waitForCondition { store.status == .completed }
        XCTAssertTrue(finished)
        XCTAssertNil(store.protectionBlock, "the earlier unreadable read was replaced by a readable one")
        XCTAssertTrue(store.isProtected(path: protectedA.path))
    }
}
