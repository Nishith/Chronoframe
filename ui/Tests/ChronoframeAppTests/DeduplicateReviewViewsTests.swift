import Foundation
import SwiftUI
import XCTest
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
@testable import ChronoframeApp
@testable import ChronoframeCore

@MainActor
final class DeduplicateReviewViewsTests: XCTestCase {
    private let savedAt = Date(timeIntervalSince1970: 1_700_000_000)

    private var restoration: DeduplicateReviewRestoration {
        DeduplicateReviewRestoration(
            decisions: DedupeDecisions(byPath: [:]),
            approvedClusterIDs: [],
            focusClusterID: nil,
            restoredDecisionCount: 4,
            droppedDecisionCount: 1,
            unduplicatedDecisionCount: 0,
            restoredGroupCount: 2,
            changedGroupCount: 1,
            settingsChanged: true,
            savedAt: savedAt
        )
    }

    private var snapshot: DeduplicateReviewSnapshot {
        DeduplicateReviewSnapshot(
            folderPath: "/dest",
            savedAt: savedAt,
            configurationFingerprint: "fp",
            decisions: [],
            approvals: [DeduplicateSavedGroupApproval(groupKey: "k", memberCount: 2)],
            focusGroupKey: nil
        )
    }

    func testBannerAndCardExposeIdentifiers() {
        XCTAssertEqual(AccessibilityIdentifiers.dedupeRestoredBanner, "dedupe.restored.banner")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeRestoredBannerDismiss, "dedupe.restored.dismiss")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeSavedReviewResume, "dedupe.saved.resume")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeSavedReviewDiscard, "dedupe.saved.discard")
        for id in [
            AccessibilityIdentifiers.dedupeRestoredBanner,
            AccessibilityIdentifiers.dedupeRestoredBannerDismiss,
            AccessibilityIdentifiers.dedupeSavedReviewResume,
            AccessibilityIdentifiers.dedupeSavedReviewDiscard,
        ] {
            XCTAssertTrue(AccessibilityIdentifiers.all.contains(id), id)
        }

        let banner = DeduplicateRestoredReviewBanner(restoration: restoration, onDismiss: {})
        _ = banner.body
        let card = DeduplicateSavedReviewCard(snapshot: snapshot, resume: {}, discard: {})
        _ = card.body
    }

    func testCardButtonsCallClosures() {
        var resumed = 0
        var discarded = 0
        var dismissed = 0
        let card = DeduplicateSavedReviewCard(
            snapshot: snapshot,
            resume: { resumed += 1 },
            discard: { discarded += 1 }
        )
        let banner = DeduplicateRestoredReviewBanner(restoration: restoration, onDismiss: { dismissed += 1 })

        card.resume()
        XCTAssertEqual(resumed, 1)
        XCTAssertEqual(discarded, 0)
        card.discard()
        XCTAssertEqual(discarded, 1)
        XCTAssertEqual(resumed, 1)

        banner.onDismiss()
        XCTAssertEqual(dismissed, 1)

        // Both views build their bodies with the closures wired in.
        _ = card.body
        _ = banner.body
    }

    // MARK: - Vocabulary (C-01: "cluster" is "group")

    private func vocabularyFixtures() -> [DuplicateCluster] {
        func member(_ name: String, _ kind: MediaKind) -> PhotoCandidate {
            PhotoCandidate(path: "/dest/\(name)", size: 1, modificationTime: 0, mediaKind: kind)
        }
        return [
            DuplicateCluster(
                kind: .exactDuplicate,
                members: [member("a.jpg", .photo), member("b.jpg", .photo)],
                suggestedKeeperIDs: ["/dest/a.jpg"],
                bytesIfPruned: 1,
                annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
            ),
            DuplicateCluster(
                kind: .nearDuplicate,
                members: [member("c.mov", .video), member("d.mov", .video)],
                suggestedKeeperIDs: [],
                bytesIfPruned: 1,
                annotation: ClusterAnnotation(confidence: .medium, matchReason: MatchReason(kind: .nearDuplicate))
            ),
        ]
    }

    /// Text of every string literal on a non-comment line, with `\( … )`
    /// interpolations removed (they hold code such as `mediaNoun(cluster)`).
    private func literalTexts(inSource source: String) -> [String] {
        var results: [String] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
            let chars = Array(line)
            var i = 0
            var current: String?
            while i < chars.count {
                let c = chars[i]
                if current == nil {
                    if c == "\"" { current = "" }
                    i += 1
                    continue
                }
                if c == "\\", i + 1 < chars.count {
                    if chars[i + 1] == "(" {
                        var depth = 0
                        i += 1
                        while i < chars.count {
                            if chars[i] == "(" { depth += 1 }
                            if chars[i] == ")" { depth -= 1; if depth == 0 { break } }
                            i += 1
                        }
                        i += 1
                        continue
                    }
                    current?.append(chars[i + 1])
                    i += 2
                    continue
                }
                if c == "\"" {
                    if let text = current { results.append(text) }
                    current = nil
                } else {
                    current?.append(c)
                }
                i += 1
            }
        }
        return results
    }

    func testNoVisibleDedupeStringSaysCluster() throws {
        // Helper strings the views expose.
        var strings: [String] = []
        let fixtures = vocabularyFixtures()
        let lanes = DeduplicateReviewLanes(clusters: fixtures, reviewedIDs: [])
        let reviewedAll = DeduplicateReviewLanes(clusters: fixtures, reviewedIDs: Set(fixtures.map(\.id)))
        strings += [lanes.safeText, lanes.checkText, lanes.doneText, reviewedAll.doneText].compactMap { $0 }
        strings += [
            TipCopy.AcceptSafeSuggestions.title,
            TipCopy.AcceptSafeSuggestions.message,
            TipCopy.DeduplicateWorkspace.title,
            TipCopy.DeduplicateWorkspace.message,
        ]
        let summary = DeduplicateCommitSummary(
            deletedCount: 2, failedCount: 1, bytesReclaimed: 10, receiptPath: nil, hardDelete: false
        )
        for copy in [DeduplicateView.completedStatusCopy(for: summary), DeduplicateView.revertedStatusCopy(for: summary)] {
            strings += [copy.message, copy.warning].compactMap { $0 }
        }
        strings += [
            DeduplicateView.trashCommitMessage(byteCount: 20_000_000_000, availableCapacity: 1_000),
            DeduplicateView.committingTitle(fileCount: 3),
            DeduplicateView.commitFooterTitle(fileCount: 3, hardDelete: false),
            DeduplicateView.commitFooterDetail(byteCount: 0, hardDelete: false),
        ]
        for cluster in fixtures {
            let member = try XCTUnwrap(cluster.members.first)
            strings += [
                DeduplicateAccessibilityText.memberCountPhrase(cluster),
                DeduplicateAccessibilityText.membersInGroupLabel(cluster),
                DeduplicateAccessibilityText.keepAllHelp(cluster),
                DeduplicateAccessibilityText.deleteAllHelp(cluster),
                DeduplicateAccessibilityText.selectedPreviewLabel(cluster),
                DeduplicateAccessibilityText.intentionallyDifferentNote(cluster),
                DeduplicateAccessibilityText.clusterRowLabel(cluster: cluster),
                DeduplicateAccessibilityText.clusterRowValue(cluster: cluster, isApproved: false, recoverableBytes: 1),
                DeduplicateAccessibilityText.rapidTriageLabel(cluster: cluster, currentIndex: 0, totalCount: 2),
                DeduplicateAccessibilityText.rapidTriageValue(cluster: cluster, reclaimableBytes: 1),
                DeduplicateAccessibilityText.selectsForKeyboardActionsHint(member),
                DeduplicateAccessibilityText.selectsForComparisonHint(member),
                DeduplicateAccessibilityText.detailsLabel(member),
                DeduplicateAccessibilityText.focusActionName(member),
            ]
        }
        for string in strings {
            XCTAssertFalse(string.lowercased().contains("cluster"), "Visible string says cluster: \(string)")
        }

        // Literals in the Deduplicate views, tip copy and sidebar-visible text.
        let testFile = URL(fileURLWithPath: #filePath)
        let sources = testFile
            .deletingLastPathComponent()      // ChronoframeAppTests
            .deletingLastPathComponent()      // Tests
            .deletingLastPathComponent()      // ui
            .appendingPathComponent("Sources/ChronoframeApp")
        let dedupeDir = sources.appendingPathComponent("Views/Deduplicate")
        var files = try FileManager.default.contentsOfDirectory(at: dedupeDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        files.append(sources.appendingPathComponent("App/Tips.swift"))
        XCTAssertGreaterThan(files.count, 5)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for literal in literalTexts(inSource: source) where literal.lowercased().contains("cluster") {
                XCTFail("\(file.lastPathComponent) has a visible literal that says cluster: \(literal)")
            }
        }
    }

    // MARK: - Quick Review, footer and free removal (FRX C-13)

    private func laneCluster(_ name: String, lane: DeduplicateReviewLane, deletes: Int = 1) -> DuplicateCluster {
        var members = [PhotoCandidate(path: "/dest/\(name)/keep.jpg", size: 100, modificationTime: 0)]
        for index in 1...deletes {
            members.append(PhotoCandidate(path: "/dest/\(name)/d\(index).jpg", size: 100, modificationTime: 0))
        }
        let kind: ClusterKind = lane == .identical ? .exactDuplicate : .nearDuplicate
        let confidence: ConfidenceLevel = lane == .lookAtEach ? .medium : .high
        return DuplicateCluster(
            kind: kind,
            members: members,
            suggestedKeeperIDs: [members[0].id],
            bytesIfPruned: Int64(deletes) * 100,
            annotation: ClusterAnnotation(confidence: confidence, matchReason: MatchReason(kind: kind))
        )
    }

    /// Members of an exact group share one identity; everything else is unique by path.
    private func scannedStore(_ clusters: [DuplicateCluster]) async throws -> DeduplicateSessionStore {
        var identities: [String: FileIdentity] = [:]
        for cluster in clusters {
            for member in cluster.members {
                let digest = cluster.kind == .exactDuplicate ? "exact-\(cluster.id.uuidString)" : "path-\(member.path)"
                identities[member.path] = FileIdentity(size: member.size, digest: digest)
            }
        }
        let engine = MockDeduplicateEngine()
        engine.clustersToEmit = clusters
        engine.summary = DeduplicateSummary(scanSnapshot: DeduplicateScanSnapshot(identitiesByPath: identities))
        let suiteName = temporaryDefaultsSuiteName("DeduplicateReviewViewsTests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let snapshotDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeduplicateReviewViewsTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: snapshotDirectory)
        }
        let store = DeduplicateSessionStore(
            engine: engine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: defaults),
            reviewSnapshotStore: DeduplicateReviewFileSnapshotStore(directory: snapshotDirectory),
            saveDebounceNanoseconds: 60_000_000_000
        )
        store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        return store
    }

    func testQuickReviewScopeIsUnreviewedGroupsOfLane() async throws {
        let identical = laneCluster("identical", lane: .identical)
        let nearlyDone = laneCluster("nearlyDone", lane: .nearlyIdentical)
        let nearlyOne = laneCluster("nearlyOne", lane: .nearlyIdentical)
        let nearlyTwo = laneCluster("nearlyTwo", lane: .nearlyIdentical)
        let lookOne = laneCluster("lookOne", lane: .lookAtEach)
        let lookDone = laneCluster("lookDone", lane: .lookAtEach)
        let store = try await scannedStore([identical, nearlyDone, nearlyOne, lookOne, nearlyTwo, lookDone])
        store.acceptSuggestionsForCluster(nearlyDone)
        store.acceptSuggestionsForCluster(lookDone)

        func scope(_ lane: DeduplicateReviewLane) -> [DuplicateCluster.ID] {
            QuickReviewScope.clusters(
                in: lane,
                from: store.clusters,
                reviewedIDs: store.approvedClusterIDs,
                laneOf: store.lane(for:)
            ).map(\.id)
        }
        XCTAssertEqual(scope(.nearlyIdentical), [nearlyOne.id, nearlyTwo.id], "Reviewed groups are left out, order is kept")
        XCTAssertEqual(scope(.lookAtEach), [lookOne.id])
        XCTAssertEqual(scope(.identical), [identical.id])
    }

    func testQuickReviewReclaimableCountsOnlyAcceptedGroups() async throws {
        let first = laneCluster("first", lane: .nearlyIdentical)
        let second = laneCluster("second", lane: .nearlyIdentical, deletes: 2)
        let store = try await scannedStore([first, second])

        XCTAssertEqual(QuickReviewScope.reclaimableBytes(in: store), 0, "Nothing accepted, nothing to reclaim")

        store.acceptSuggestionsForCluster(first)
        XCTAssertEqual(QuickReviewScope.reclaimableBytes(in: store), 100)
        XCTAssertEqual(QuickReviewScope.reclaimableBytes(in: store), store.reviewedDeletionPlan().totalBytes)
    }

    /// Quick Review opens with nothing accepted; "Zero KB reclaimable" is not a figure worth showing.
    func testQuickReviewShowsNoReclaimableFigureAtZero() {
        XCTAssertNil(QuickReviewScope.reclaimableText(bytes: 0))
        XCTAssertEqual(QuickReviewScope.reclaimableText(bytes: 8_000), "8 KB reclaimable")

        let cluster = laneCluster("zero", lane: .nearlyIdentical)
        XCTAssertFalse(
            DeduplicateAccessibilityText.rapidTriageValue(cluster: cluster, reclaimableBytes: 0).contains("reclaimable"),
            "VoiceOver hears the same as the header shows"
        )
    }

    func testAcceptTheRestOnlyForNearlyIdenticalAfterFirstGroup() {
        XCTAssertNil(QuickReviewScope.acceptTheRestCount(lane: .nearlyIdentical, currentIndex: 0, remainingInLane: 5),
                     "Not before the person has passed a group")
        XCTAssertEqual(QuickReviewScope.acceptTheRestCount(lane: .nearlyIdentical, currentIndex: 1, remainingInLane: 5), 5)
        XCTAssertEqual(QuickReviewScope.acceptTheRestCount(lane: .nearlyIdentical, currentIndex: 4, remainingInLane: 1), 1)
        XCTAssertNil(QuickReviewScope.acceptTheRestCount(lane: .nearlyIdentical, currentIndex: 2, remainingInLane: 0),
                     "Not when no group remains")
        XCTAssertNil(QuickReviewScope.acceptTheRestCount(lane: .lookAtEach, currentIndex: 3, remainingInLane: 5))
        XCTAssertNil(QuickReviewScope.acceptTheRestCount(lane: .identical, currentIndex: 3, remainingInLane: 5))

        XCTAssertEqual(QuickReviewScope.acceptTheRestTitle(remaining: 5), "Accept the Rest (5)")
        XCTAssertEqual(QuickReviewScope.acceptTheRestTitle(remaining: 1_200), "Accept the Rest (\(1_200.formatted()))")
        XCTAssertEqual(AccessibilityIdentifiers.quickReviewAcceptRest, "quickReview.acceptRest")
    }

    /// "Accept the Rest" is the groups from the person's position on. A group they skipped
    /// earlier stays unreviewed, and the count on the button is exactly what it accepts.
    func testAcceptTheRestLeavesSkippedGroupsAloneAndCountMatches() async throws {
        let first = laneCluster("first", lane: .nearlyIdentical)
        let skipped = laneCluster("skipped", lane: .nearlyIdentical)
        let third = laneCluster("third", lane: .nearlyIdentical)
        let fourth = laneCluster("fourth", lane: .nearlyIdentical)
        let store = try await scannedStore([first, skipped, third, fourth])
        let walk = QuickReviewScope.clusters(
            in: .nearlyIdentical,
            from: store.clusters,
            reviewedIDs: store.approvedClusterIDs,
            laneOf: store.lane(for:)
        )
        XCTAssertEqual(walk.map(\.id), [first.id, skipped.id, third.id, fourth.id])

        // Accept the first group, skip the second, then stop on the third.
        store.acceptSuggestionsForCluster(first)
        let currentIndex = 2
        let rest = QuickReviewScope.restClusters(from: walk, currentIndex: currentIndex, reviewedIDs: store.approvedClusterIDs)
        XCTAssertEqual(rest.map(\.id), [third.id, fourth.id])
        XCTAssertEqual(
            QuickReviewScope.acceptTheRestCount(lane: .nearlyIdentical, currentIndex: currentIndex, remainingInLane: rest.count),
            2
        )

        store.acceptSuggestions(forClusters: rest)

        XCTAssertEqual(store.approvedClusterIDs, [first.id, third.id, fourth.id], "The skipped group is not accepted")
        XCTAssertFalse(store.approvedClusterIDs.contains(skipped.id))
        XCTAssertEqual(store.laneSummaries[.nearlyIdentical]?.groups, 1, "The skipped group is still waiting for review")
    }

    func testQuickReviewCompletionScreenClampsAdvanceAndProducesNoComparisonPair() {
        // CF-46: Advancing past the last group must stay clamped at totalCount and progress <= 1.0.
        XCTAssertEqual(QuickReviewScope.nextIndexAfterAdvance(currentIndex: 0, totalCount: 2), 1)
        XCTAssertEqual(QuickReviewScope.nextIndexAfterAdvance(currentIndex: 1, totalCount: 2), 2)
        XCTAssertEqual(QuickReviewScope.nextIndexAfterAdvance(currentIndex: 2, totalCount: 2), 2)
        XCTAssertEqual(QuickReviewScope.nextIndexAfterAdvance(currentIndex: 5, totalCount: 2), 2)
        XCTAssertEqual(QuickReviewScope.nextIndexAfterAdvance(currentIndex: 0, totalCount: 0), 0)
        XCTAssertEqual(QuickReviewScope.nextIndexAfterAdvance(currentIndex: -1, totalCount: 3), 1)

        XCTAssertEqual(QuickReviewScope.progress(currentIndex: 2, totalCount: 2), 1.0, accuracy: 0.0001)
        XCTAssertEqual(QuickReviewScope.progress(currentIndex: 5, totalCount: 2), 1.0, accuracy: 0.0001)
        XCTAssertEqual(QuickReviewScope.progress(currentIndex: 0, totalCount: 0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(QuickReviewScope.progress(currentIndex: -1, totalCount: 3), 0.0, accuracy: 0.0001)

        // CF-46: Completion screen (nil cluster) or single-member cluster must never produce a sheet pair.
        XCTAssertNil(QuickReviewScope.comparisonPair(for: nil) { _, _ in false })
        let singleton = DuplicateCluster(
            kind: .nearDuplicate,
            members: [PhotoCandidate(path: "/lib/only.jpg", size: 100, modificationTime: 0)],
            suggestedKeeperIDs: ["/lib/only.jpg"],
            bytesIfPruned: 0
        )
        XCTAssertNil(QuickReviewScope.comparisonPair(for: singleton) { member, cluster in
            cluster.suggestedKeeperIDs.contains(member.id)
        })

        // Valid 2-member cluster resolves keeper and other cleanly (even if suggestedKeeperIDs is empty).
        let memberA = PhotoCandidate(path: "/lib/a.jpg", size: 100, modificationTime: 0)
        let memberB = PhotoCandidate(path: "/lib/b.jpg", size: 100, modificationTime: 0)
        let pairCluster = DuplicateCluster(
            kind: .nearDuplicate,
            members: [memberA, memberB],
            suggestedKeeperIDs: [memberB.id],
            bytesIfPruned: 100
        )
        let pair = QuickReviewScope.comparisonPair(for: pairCluster) { member, cluster in
            cluster.suggestedKeeperIDs.contains(member.id)
        }
        XCTAssertEqual(pair, QuickReviewScope.ComparisonPair(leftPath: memberB.path, rightPath: memberA.path))

        // Positive fallback: when no member is flagged as suggested keeper, fall back to first vs second member.
        let fallbackPair = QuickReviewScope.comparisonPair(for: pairCluster) { _, _ in false }
        XCTAssertEqual(fallbackPair, QuickReviewScope.ComparisonPair(leftPath: memberA.path, rightPath: memberB.path))
    }

    func testAcceptTheRestLeavesOutGroupsReviewedSinceTheWalkStarted() async throws {
        let one = laneCluster("one", lane: .nearlyIdentical)
        let two = laneCluster("two", lane: .nearlyIdentical)
        let three = laneCluster("three", lane: .nearlyIdentical)
        let store = try await scannedStore([one, two, three])
        store.acceptSuggestionsForCluster(three)
        let rest = QuickReviewScope.restClusters(
            from: [one, two, three],
            currentIndex: 1,
            reviewedIDs: store.approvedClusterIDs
        )
        XCTAssertEqual(rest.map(\.id), [two.id])
        XCTAssertTrue(QuickReviewScope.restClusters(from: [one, two, three], currentIndex: 3, reviewedIDs: []).isEmpty)
    }

    func testFullyMarkedNoticeText() {
        XCTAssertNil(DeduplicateFooterCopy.fullyMarkedNotice(groupCount: 0))
        XCTAssertEqual(
            DeduplicateFooterCopy.fullyMarkedNotice(groupCount: 3),
            "3 groups have every photo marked Delete. Chronoframe skips a group when nothing in it is kept. Mark one Keep in each to include them."
        )
        XCTAssertEqual(
            DeduplicateFooterCopy.fullyMarkedNotice(groupCount: 1),
            "1 group has every photo marked Delete. Chronoframe skips a group when nothing in it is kept. Mark one Keep in it to include it."
        )
        XCTAssertEqual(
            DeduplicateFooterCopy.fullyMarkedNotice(groupCount: 1_200)?.prefix(30),
            "\(1_200.formatted()) groups have every photo marked Delete.".prefix(30)
        )
        XCTAssertEqual(
            DeduplicateFooterCopy.dialogMessage("Files will move.", fullyMarkedGroupCount: 0),
            "Files will move."
        )
        XCTAssertEqual(
            DeduplicateFooterCopy.dialogMessage("Files will move.", fullyMarkedGroupCount: 2),
            "Files will move. 2 groups have every photo marked Delete. Chronoframe skips a group when nothing in it is kept. Mark one Keep in each to include them."
        )
    }

    func testFreeRemovalLineAndButtonTitles() {
        XCTAssertEqual(
            DeduplicateFooterCopy.freeRemovalLine(remaining: 2, reviewedCount: 4),
            "You can remove 2 duplicates free. Your reviewed groups hold 4."
        )
        XCTAssertEqual(
            DeduplicateFooterCopy.freeRemovalLine(remaining: 1, reviewedCount: 4),
            "You can remove 1 duplicate free. Your reviewed groups hold 4."
        )
        XCTAssertEqual(
            DeduplicateFooterCopy.freeRemovalLine(remaining: 0, reviewedCount: 4),
            "Your free removals are used up."
        )
        XCTAssertEqual(
            DeduplicateFooterCopy.freeRemovalLine(remaining: 20, reviewedCount: 1_200),
            "You can remove 20 duplicates free. Your reviewed groups hold \(1_200.formatted())."
        )
        XCTAssertEqual(DeduplicateFooterCopy.freeBatchCommitTitle(fileCount: 2), "Move 2 Files to Trash Free")
        XCTAssertEqual(DeduplicateFooterCopy.freeBatchCommitTitle(fileCount: 1), "Move 1 File to Trash Free")
        XCTAssertEqual(DeduplicateFooterCopy.unlockAllTitle(count: 4), "Unlock to Remove All 4")
        XCTAssertEqual(DeduplicateFooterCopy.unlockAllTitle(count: 1_200), "Unlock to Remove All \(1_200.formatted())")
        // One duplicate has no "all": it must not read "Remove All 1".
        XCTAssertEqual(DeduplicateFooterCopy.unlockAllTitle(count: 1), "Unlock to Remove 1 Duplicate")

        // The line appears only when the allowance applies and the reviewed plan exceeds it.
        XCTAssertTrue(DeduplicateFooterCopy.showsFreeRemoval(remaining: 2, reviewedCount: 4))
        XCTAssertTrue(DeduplicateFooterCopy.showsFreeRemoval(remaining: 0, reviewedCount: 1))
        XCTAssertFalse(DeduplicateFooterCopy.showsFreeRemoval(remaining: 4, reviewedCount: 4))
        XCTAssertFalse(DeduplicateFooterCopy.showsFreeRemoval(remaining: 5, reviewedCount: 4))
        XCTAssertFalse(DeduplicateFooterCopy.showsFreeRemoval(remaining: nil, reviewedCount: 4))
        XCTAssertFalse(DeduplicateFooterCopy.showsFreeRemoval(remaining: 0, reviewedCount: 0))

        // After a free removal the summary says what is still waiting.
        let summary = DeduplicateCommitSummary(deletedCount: 2, failedCount: 0, bytesReclaimed: 10_000_000, receiptPath: nil, hardDelete: false)
        XCTAssertEqual(
            DeduplicateView.completedStatusCopy(for: summary, deferredFileCount: 2).message,
            (DeduplicateView.completedStatusCopy(for: summary).message ?? "")
                + "\n2 more are waiting. Your choices are saved; scan again to continue."
        )
        XCTAssertEqual(
            DeduplicateFooterCopy.waitingLine(deferredFileCount: 1_200),
            "\(1_200.formatted()) more are waiting. Your choices are saved; scan again to continue."
        )
        XCTAssertNil(DeduplicateView.completedStatusCopy(for: summary, deferredFileCount: nil).message?.range(of: "waiting"))
        XCTAssertNil(DeduplicateView.completedStatusCopy(for: summary, deferredFileCount: 0).message?.range(of: "waiting"))
    }

    func testWaitingLineHasASingularForm() throws {
        XCTAssertEqual(
            DeduplicateFooterCopy.waitingLine(deferredFileCount: 1),
            "1 more is waiting. Your choices are saved; scan again to continue."
        )
        XCTAssertEqual(
            DeduplicateFooterCopy.waitingLine(deferredFileCount: 2),
            "2 more are waiting. Your choices are saved; scan again to continue."
        )
        let summary = DeduplicateCommitSummary(deletedCount: 1, failedCount: 0, bytesReclaimed: 10_000_000, receiptPath: nil, hardDelete: false)
        XCTAssertTrue(
            (DeduplicateView.completedStatusCopy(for: summary, deferredFileCount: 1).message ?? "")
                .hasSuffix("\n1 more is waiting. Your choices are saved; scan again to continue.")
        )

        let german = try germanAppBundle()
        XCTAssertEqual(
            german.localizedString(forKey: "1 more is waiting. Your choices are saved; scan again to continue.", value: nil, table: nil),
            "1 weitere Datei wartet. Deine Auswahl ist gespeichert; scanne erneut, um fortzufahren."
        )
        XCTAssertEqual(
            german.localizedString(forKey: "%@ more are waiting. Your choices are saved; scan again to continue.", value: nil, table: nil),
            "%@ weitere warten. Deine Auswahl ist gespeichert; scanne erneut, um fortzufahren."
        )
    }

    func testFooterStatusCountsFollowTheFreeBatchButton() async throws {
        let first = laneCluster("first", lane: .identical, deletes: 2)
        let second = laneCluster("second", lane: .identical, deletes: 2)
        let store = try await scannedStore([first, second])
        store.acceptSuggestions(in: .identical)
        let reviewed = store.reviewedDeletionPlan()
        XCTAssertEqual(reviewed.count, 4)
        let batch = try XCTUnwrap(store.freeBatchOffer(remaining: 2))

        // Beside "Move 2 Files to Trash Free" the status says 2 files, not 4;
        // the free line above it carries the rest.
        let free = DeduplicateFooterCopy.statusCounts(
            reviewedFileCount: reviewed.count, reviewedBytes: reviewed.totalBytes, freeBatch: batch
        )
        XCTAssertEqual(free.files, 2)
        XCTAssertEqual(free.bytes, batch.plan.totalBytes)
        XCTAssertLessThan(free.bytes, reviewed.totalBytes)

        let ordinary = DeduplicateFooterCopy.statusCounts(
            reviewedFileCount: reviewed.count, reviewedBytes: reviewed.totalBytes, freeBatch: nil
        )
        XCTAssertEqual(ordinary.files, 4)
        XCTAssertEqual(ordinary.bytes, reviewed.totalBytes)
    }

    func testFooterAcceptIsDisabledWhenNoIdenticalGroupIsWaiting() async throws {
        let nearly = laneCluster("nearly", lane: .nearlyIdentical)
        let identical = laneCluster("identical", lane: .identical)
        let store = try await scannedStore([nearly, identical])
        XCTAssertTrue(DeduplicateFooterCopy.hasIdenticalCopiesToAccept(in: store))

        DeduplicateFooterCopy.acceptIdenticalCopies(in: store)
        XCTAssertFalse(DeduplicateFooterCopy.hasIdenticalCopiesToAccept(in: store), "Accepted: nothing identical left")

        let onlyNearly = try await scannedStore([laneCluster("only", lane: .nearlyIdentical)])
        XCTAssertFalse(DeduplicateFooterCopy.hasIdenticalCopiesToAccept(in: onlyNearly))
        let empty = try await scannedStore([])
        XCTAssertFalse(DeduplicateFooterCopy.hasIdenticalCopiesToAccept(in: empty))
    }

    func testFooterAcceptCallsIdenticalLaneOnly() async throws {
        let identicalOne = laneCluster("identicalOne", lane: .identical)
        let identicalTwo = laneCluster("identicalTwo", lane: .identical)
        let nearly = laneCluster("nearly", lane: .nearlyIdentical)
        let look = laneCluster("look", lane: .lookAtEach)
        let store = try await scannedStore([identicalOne, nearly, identicalTwo, look])

        DeduplicateFooterCopy.acceptIdenticalCopies(in: store)

        XCTAssertEqual(store.approvedClusterIDs, [identicalOne.id, identicalTwo.id])
        XCTAssertFalse(store.approvedClusterIDs.contains(nearly.id), "Nearly identical groups go through Quick Review")
        XCTAssertFalse(store.approvedClusterIDs.contains(look.id))

        XCTAssertEqual(CommitFooterButtonDensity.full.acceptAllTitle, "Accept Identical Copies")
        XCTAssertEqual(CommitFooterButtonDensity.compact.acceptAllTitle, "Accept Identical")
        XCTAssertEqual(
            DeduplicateFooterCopy.acceptIdenticalMenuTitle(groupCount: 3),
            "Accept Identical Copies (3)"
        )
        XCTAssertEqual(
            DeduplicateFooterCopy.acceptIdenticalHelp,
            "Keeps one file in every group of identical copies and marks the rest for the Trash"
        )
    }

    func testConfirmationCountUsesPreparedPlan() async throws {
        let first = laneCluster("first", lane: .identical, deletes: 2)
        let second = laneCluster("second", lane: .identical, deletes: 2)
        let store = try await scannedStore([first, second])
        store.acceptSuggestions(in: .identical)

        XCTAssertEqual(DeduplicateFooterCopy.confirmationFileCount(for: store), 4, "No prepared plan: the reviewed plan")

        XCTAssertNotNil(store.prepareFreeBatchCommitPlan(remaining: 2))
        XCTAssertEqual(
            DeduplicateFooterCopy.confirmationFileCount(for: store), 2,
            "A free batch is confirmed with the batch's number"
        )
        XCTAssertEqual(store.reviewedDeletionPlan().count, 4)

        store.discardPreparedCommitPlan()
        XCTAssertEqual(DeduplicateFooterCopy.confirmationFileCount(for: store), 4, "Cancelling discards the batch")
    }

    func testNewDedupeIdentifiersAreRegistered() {
        let identifiers = [
            AccessibilityIdentifiers.dedupeLanesQuickReviewNearlyIdentical,
            AccessibilityIdentifiers.quickReviewAcceptRest,
            AccessibilityIdentifiers.dedupeFreeBatchCommit,
            AccessibilityIdentifiers.dedupeUnlockAll,
        ]
        XCTAssertEqual(identifiers, [
            "dedupe.lanes.quickReviewNearlyIdentical",
            "quickReview.acceptRest",
            "dedupe.freeBatchCommit",
            "dedupe.unlockAll",
        ])
        for id in identifiers {
            XCTAssertTrue(AccessibilityIdentifiers.all.contains(id), id)
        }
        // Existing identifiers stay on their controls (D-FRX-19).
        XCTAssertEqual(AccessibilityIdentifiers.dedupeLanesAcceptSafe, "dedupe.lanes.acceptSafe")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeLanesQuickReview, "dedupe.lanes.quickReview")
    }

    /// With the lanes bar compact the Options menu is the only way into Quick
    /// Review, so it must not open a lane with nothing waiting while another has groups.
    func testMenuQuickReviewOpensNearlyIdenticalWhileThatLaneHasGroups() {
        XCTAssertEqual(DeduplicateFooterCopy.menuQuickReviewLane(nearlyIdenticalGroups: 3), .nearlyIdentical)
        XCTAssertEqual(DeduplicateFooterCopy.menuQuickReviewLane(nearlyIdenticalGroups: 1), .nearlyIdentical)
        XCTAssertEqual(DeduplicateFooterCopy.menuQuickReviewLane(nearlyIdenticalGroups: 0), .lookAtEach)
    }

    func testUnlockAllTitleIsGermanAndSingularForOne() throws {
        let de = try germanAppBundle()
        XCTAssertEqual(DeduplicateFooterCopy.unlockAllTitle(count: 4, bundle: de), "Freischalten, um alle 4 zu entfernen")
        XCTAssertEqual(DeduplicateFooterCopy.unlockAllTitle(count: 1, bundle: de), "Freischalten, um 1 Duplikat zu entfernen")
    }
}
