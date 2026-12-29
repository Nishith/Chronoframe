import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// planning#143: the review footer asks for the reviewed plan on every render, so the store
/// builds it once per change of its inputs. A commit never takes the stored copy.
final class DeduplicateReviewedPlanCacheTests: XCTestCase {
    private func group(_ folder: String) -> DuplicateCluster {
        let paths = ["/dest/\(folder)/keep.jpg", "/dest/\(folder)/copy.jpg"]
        return DuplicateCluster(
            kind: .exactDuplicate,
            members: paths.map { PhotoCandidate(path: $0, size: 100, modificationTime: 0) },
            suggestedKeeperIDs: [paths[0]],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
        )
    }

    @MainActor
    private func scan(_ store: DeduplicateSessionStore) async {
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
    }

    @MainActor
    private func makeStore(engine: MockDeduplicateEngine) throws -> DeduplicateSessionStore {
        let suiteName = temporaryDefaultsSuiteName("DeduplicateReviewedPlanCacheTests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        return DeduplicateSessionStore(
            engine: engine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: defaults),
            reviewSnapshotStore: InMemoryDeduplicateReviewSnapshotStore(),
            saveDebounceNanoseconds: 60_000_000_000
        )
    }

    private func rules(
        protecting folders: [String] = [], problems: [DeduplicateFolderRulesProblem] = []
    ) -> ResolvedDeduplicateFolderRules {
        ResolvedDeduplicateFolderRules(protectedFolders: folders, preferredFolders: [], problems: problems)
    }

    @MainActor
    func testUnchangedReviewBuildsThePlanOnce() async throws {
        let store = try makeStore(engine: MockDeduplicateEngine(clusters: [group("a"), group("b")]))
        await scan(store)
        store.approveCluster(store.clusters[0].id)

        let before = store.reviewedPlanBuildCount
        let first = store.reviewedDeletionPlan()
        for _ in 0..<5 {
            XCTAssertEqual(store.reviewedDeletionPlan(), first)
        }

        XCTAssertEqual(store.reviewedPlanBuildCount - before, 1)
        XCTAssertEqual(first.items.map(\.path), ["/dest/a/copy.jpg"])
    }

    // AGENTS-INVARIANT: 17
    @MainActor
    func testEveryInputChangeGivesAnUpdatedPlan() async throws {
        let a = group("a")
        let b = group("b")
        let engine = MockDeduplicateEngine(clusters: [a, b])
        let store = try makeStore(engine: engine)
        await scan(store)
        /// The planned paths, asked twice so a stale stored plan would show.
        func planned() -> [String] {
            _ = store.reviewedDeletionPlan()
            return store.reviewedDeletionPlan().items.map(\.path).sorted()
        }

        XCTAssertEqual(planned(), [], "nothing is reviewed yet")
        store.approveCluster(a.id)
        XCTAssertEqual(planned(), ["/dest/a/copy.jpg"])

        store.setDecision(.keep, forPath: "/dest/a/copy.jpg", inCluster: a.id)
        XCTAssertEqual(planned(), [])
        store.decisions = DedupeDecisions(byPath: ["/dest/a/keep.jpg": .delete, "/dest/a/copy.jpg": .keep])
        XCTAssertEqual(planned(), ["/dest/a/keep.jpg"])

        store.approvedClusterIDs = [a.id, b.id]
        XCTAssertEqual(planned(), ["/dest/a/keep.jpg", "/dest/b/copy.jpg"])

        store.applyFolderRules(rules(protecting: ["/dest/b"]), forRoot: "/dest")
        XCTAssertEqual(planned(), ["/dest/a/keep.jpg"])
        store.applyFolderRules(rules(problems: [.unreadable]), forRoot: "/dest")
        XCTAssertEqual(planned(), [], "a protection block stops every removal")
        store.applyFolderRules(rules(), forRoot: "/dest")
        XCTAssertEqual(planned(), ["/dest/a/keep.jpg", "/dest/b/copy.jpg"])

        // A new scan: the same groups with new identities.
        let edited = FileIdentity(size: 100, digest: "read-by-the-second-scan")
        var summary = DeduplicateSummary()
        summary.scanSnapshot = testScanSnapshot(
            for: [a, b], additionalIdentities: ["/dest/a/copy.jpg": edited, "/dest/a/keep.jpg": edited]
        )
        engine.summary = summary
        await scan(store)
        XCTAssertEqual(planned(), [], "the new scan starts unreviewed")
        store.approveCluster(a.id)
        XCTAssertEqual(store.reviewedDeletionPlan().items.map(\.expectedIdentity), [edited])

        store.reset()
        XCTAssertEqual(planned(), [])
    }

    // AGENTS-INVARIANT: 17
    @MainActor
    func testACommitBuildsItsPlanAgain() async throws {
        let engine = MockDeduplicateEngine(clusters: [group("a")])
        let store = try makeStore(engine: engine)
        await scan(store)
        store.approveCluster(store.clusters[0].id)
        _ = store.reviewedDeletionPlan()

        var before = store.reviewedPlanBuildCount
        store.prepareReviewedCommitPlan()
        XCTAssertEqual(store.reviewedPlanBuildCount - before, 1, "the confirmation never shows a stored plan")

        store.discardPreparedCommitPlan()
        _ = store.reviewedDeletionPlan()
        before = store.reviewedPlanBuildCount
        XCTAssertTrue(store.commitReviewed(configuration: DeduplicateConfiguration(destinationPath: "/dest")))
        XCTAssertEqual(store.reviewedPlanBuildCount - before, 1, "nor does the commit")
        XCTAssertEqual(engine.lastCommitPlan?.items.map(\.path), ["/dest/a/copy.jpg"])
    }
}
