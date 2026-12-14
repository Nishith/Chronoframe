import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// CF-18 through the store's Accept paths: accepting one group never turns a file
/// another group keeps into Delete, whichever group is accepted first.
@MainActor
final class DeduplicateSessionStoreKeepWinsTests: XCTestCase {
    private let copyA = PhotoCandidate(path: "/dest/A/1.jpg", size: 100, modificationTime: 0, qualityScore: 0.9)
    private let copyB = PhotoCandidate(path: "/dest/B/1.jpg", size: 100, modificationTime: 0, qualityScore: 0.5)
    private let lookAlike = PhotoCandidate(path: "/dest/A/1b.jpg", size: 120, modificationTime: 0, qualityScore: 0.95)

    /// Exact group [A (keeper), B] and a high-confidence near group [L (keeper), A, B].
    private var exact: DuplicateCluster!
    private var near: DuplicateCluster!

    override func setUp() async throws {
        let high = ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
        exact = DuplicateCluster(
            kind: .exactDuplicate,
            members: [copyA, copyB],
            suggestedKeeperIDs: [copyA.path],
            bytesIfPruned: 100,
            annotation: high
        )
        near = DuplicateCluster(
            kind: .nearDuplicate,
            members: [lookAlike, copyA, copyB],
            suggestedKeeperIDs: [lookAlike.path],
            bytesIfPruned: 200,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .nearDuplicate))
        )
    }

    private func scannedStore() async -> DeduplicateSessionStore {
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine(clusters: [exact, near]))
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        _ = await waitForCondition { store.status == .readyToReview }
        return store
    }

    private func assertKeepWins(_ store: DeduplicateSessionStore, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(store.decisions.byPath[copyA.path], .keep, "The exact group's keeper survives", file: file, line: line)
        XCTAssertEqual(store.decisions.byPath[copyB.path], .delete, "The approved exact cleanup still happens", file: file, line: line)
        XCTAssertEqual(store.decisions.byPath[lookAlike.path], .keep, file: file, line: line)
        XCTAssertFalse(store.fullyMarkedClusterIDs.contains(exact.id), "The exact group is not left all-Delete", file: file, line: line)
    }

    // AGENTS-INVARIANT: 6
    func testAcceptingGroupsOneByOneKeepsTheOtherGroupsKeeperInEitherOrder() async {
        let exactFirst = await scannedStore()
        exactFirst.acceptSuggestionsForCluster(exact)
        exactFirst.acceptSuggestionsForCluster(near)
        assertKeepWins(exactFirst)

        let nearFirst = await scannedStore()
        nearFirst.acceptSuggestionsForCluster(near)
        nearFirst.acceptSuggestionsForCluster(exact)
        assertKeepWins(nearFirst)
    }

    func testAcceptingListedGroupsKeepsTheOtherGroupsKeeperInEitherOrder() async {
        let exactFirst = await scannedStore()
        exactFirst.acceptSuggestions(forClusters: [exact])
        exactFirst.acceptSuggestions(forClusters: [near])
        assertKeepWins(exactFirst)

        let nearFirst = await scannedStore()
        nearFirst.acceptSuggestions(forClusters: [near])
        nearFirst.acceptSuggestions(forClusters: [exact])
        assertKeepWins(nearFirst)
    }

    func testAcceptingALaneKeepsAFileAnApprovedGroupKeeps() async {
        let store = await scannedStore()
        store.acceptSuggestionsForCluster(exact)
        store.acceptSuggestions(in: .nearlyIdentical)
        XCTAssertTrue(store.approvedClusterIDs.contains(near.id))
        assertKeepWins(store)
    }

    func testQuickReviewPreviewMatchesWhatAcceptStores() async {
        let store = await scannedStore()
        XCTAssertEqual(store.suggestedDecision(for: copyA, in: near), .keep, "A is another group's keeper")
        XCTAssertEqual(store.suggestedDecision(for: copyB, in: near), .delete)
        XCTAssertEqual(store.suggestedDecision(for: lookAlike, in: near), .keep)

        store.acceptSuggestionsForCluster(exact)
        for member in near.members {
            let preview = store.suggestedDecision(for: member, in: near)
            store.acceptSuggestionsForCluster(near)
            XCTAssertEqual(store.decisions.byPath[member.path], preview, member.path)
        }
    }

    func testNearlyIdenticalLaneSummaryCountsOnlyWhatAcceptRemoves() async {
        let store = await scannedStore()
        XCTAssertEqual(store.laneSummaries[.nearlyIdentical]?.files, 1, "Only B: A is the exact group's keeper")
    }
}
