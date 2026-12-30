import Foundation
import XCTest
#if canImport(ChronoframeAppCore)
@testable import ChronoframeAppCore
#endif
@testable import ChronoframeApp
@testable import ChronoframeCore

/// The review surfaces of Protected Folders (C-09): the lock and disabled Delete on a protected
/// member, the Keep reading, the context menu, the "Protect This Folder" shortcut, the keeper star
/// and the footer line. The views read through small pure helpers, so these tests drive the helpers
/// with a real session store and need no rendering. Temp paths only; nothing touches disk.
@MainActor
final class DeduplicateProtectedReviewTests: XCTestCase {
    private let root = "/dest"
    private let albums = "/dest/Albums"

    // Group A: exact, automatically eligible. The clusterer's pick is outside Albums; the protected
    // copy is inside it.
    private let keeperA = PhotoCandidate(path: "/dest/x/a-keep.jpg", size: 100, modificationTime: 0)
    private let protectedA = PhotoCandidate(path: "/dest/Albums/a-prot.jpg", size: 100, modificationTime: 0)
    // Group B: exact, nothing protected.
    private let keeperB = PhotoCandidate(path: "/dest/x/b-keep.jpg", size: 10, modificationTime: 0)
    private let dupB = PhotoCandidate(path: "/dest/x/b-dup.jpg", size: 10, modificationTime: 0)

    private func cluster(
        kind: ClusterKind = .exactDuplicate,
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

    private lazy var groupA = cluster(members: [keeperA, protectedA])
    private lazy var groupB = cluster(members: [keeperB, dupB])

    private func rules(protecting folders: [String]) -> ResolvedDeduplicateFolderRules {
        ResolvedDeduplicateFolderRules(protectedFolders: folders, preferredFolders: [], problems: [])
    }

    /// Members of an exact group share one identity; everything else is unique by path.
    private func scannedStore(
        _ clusters: [DuplicateCluster],
        protecting protectedFolders: [String] = [],
        sidecarOwners: [String: Set<String>] = [:]
    ) async throws -> DeduplicateSessionStore {
        var identities: [String: FileIdentity] = [:]
        for cluster in clusters {
            for member in cluster.members {
                let digest = cluster.kind == .exactDuplicate ? "exact-\(cluster.id.uuidString)" : "path-\(member.path)"
                identities[member.path] = FileIdentity(size: member.size, digest: digest)
            }
        }
        for sidecar in sidecarOwners.keys {
            identities[sidecar] = FileIdentity(size: 1, digest: "path-\(sidecar)")
        }
        let engine = MockDeduplicateEngine()
        engine.clustersToEmit = clusters
        engine.summary = DeduplicateSummary(scanSnapshot: DeduplicateScanSnapshot(
            identitiesByPath: identities, sidecarOwners: sidecarOwners
        ))
        let suiteName = temporaryDefaultsSuiteName("DeduplicateProtectedReviewTests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let snapshotDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeduplicateProtectedReviewTests-\(UUID().uuidString)", isDirectory: true)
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
        var configuration = DeduplicateConfiguration(destinationPath: root)
        configuration.protectedFolders = protectedFolders
        store.startScan(configuration: configuration)
        let ready = await waitForCondition { store.status == .readyToReview }
        XCTAssertTrue(ready)
        return store
    }

    // MARK: - Rows

    // AGENTS-INVARIANT: 35
    func testProtectedMemberShowsTheLockAndTheDeleteChoiceIsDisabled() async throws {
        let store = try await scannedStore([groupA, groupB])
        store.applyFolderRules(rules(protecting: [albums]))
        let review = DeduplicateProtectedReview(cluster: groupA, store: store)

        XCTAssertTrue(review.isProtected(protectedA))
        XCTAssertEqual(review.glyph(for: protectedA, decision: .keep), .protected)
        XCTAssertEqual(DedupeDecisionGlyph.protected.symbolName, "lock.fill")
        XCTAssertEqual(DedupeDecisionGlyph.protected.label, "Protected")
        XCTAssertFalse(review.offersDelete(for: protectedA), "Delete is disabled for a protected member")

        // A member outside the folder is untouched: normal glyph, Delete available.
        XCTAssertFalse(review.isProtected(keeperA))
        XCTAssertEqual(review.glyph(for: keeperA, decision: .keep), .keep)
        XCTAssertEqual(review.glyph(for: keeperA, decision: .delete), .delete)
        XCTAssertTrue(review.offersDelete(for: keeperA))

        // Setting Delete on the protected member through the store changes nothing.
        store.setDecision(.delete, forPath: protectedA.path)
        XCTAssertNotEqual(store.decisions.byPath[protectedA.path], .delete)
    }

    /// VoiceOver names the keeper the star is on, not the clusterer's pick.
    func testRowAndQuickReviewLabelsNameTheStarredKeeper() async throws {
        let store = try await scannedStore([groupA, groupB])
        store.applyFolderRules(rules(protecting: [albums]))

        let starred = { (member: PhotoCandidate) in store.isSuggestedKeeper(member, in: self.groupA) }
        for label in [
            DeduplicateAccessibilityText.clusterRowLabel(cluster: groupA, isSuggestedKeeper: starred),
            DeduplicateAccessibilityText.rapidTriageLabel(
                cluster: groupA, currentIndex: 0, totalCount: 2, isSuggestedKeeper: starred
            ),
        ] {
            XCTAssertTrue(label.contains("suggested keeper a prot"), label)
        }
    }

    // AGENTS-INVARIANT: 35
    func testProtectedMemberReadsKeepEvenWithASavedDelete() async throws {
        let store = try await scannedStore([groupA, groupB])
        // A saved review that still says Delete for a file that is now protected, and no rules
        // applied yet: the store's own decision map says Delete.
        store.decisions = DedupeDecisions(byPath: [protectedA.path: .delete])
        XCTAssertEqual(store.decisions.effectiveDecision(for: protectedA, in: groupA), .delete)

        // Rules are applied to the review (the shortcut path): the row reads Keep, whichever way
        // the saved map is read.
        store.applyFolderRules(rules(protecting: [albums]))
        let review = DeduplicateProtectedReview(cluster: groupA, store: store)
        XCTAssertEqual(review.effectiveDecision(for: protectedA, in: groupA, decisions: store.decisions), .keep)

        // Even a decision map that was never reconciled reads Keep through the review.
        let stale = DedupeDecisions(byPath: [protectedA.path: .delete])
        XCTAssertEqual(review.effectiveDecision(for: protectedA, in: groupA, decisions: stale), .keep)
        // An unprotected member keeps reading its own decision.
        let staleDelete = DedupeDecisions(byPath: [keeperA.path: .delete])
        XCTAssertEqual(review.effectiveDecision(for: keeperA, in: groupA, decisions: staleDelete), .delete)
    }

    /// A Live Photo still outside the protected folder whose movie is inside it: the planner keeps the
    /// still, so the row must read Keep, show the lock and offer no Delete.
    // AGENTS-INVARIANT: 35
    func testMemberKeptBecauseItsPartnerIsProtectedShowsTheLockAndNoDelete() async throws {
        let still = PhotoCandidate(
            path: "/dest/x/IMG_1.HEIC", size: 10, modificationTime: 0,
            isLivePhotoStill: true, pairedPath: "/dest/Albums/IMG_1.MOV"
        )
        let group = cluster(members: [keeperB, still])
        let store = try await scannedStore([group, groupA])
        XCTAssertEqual(store.decisions.byPath[still.path], .delete, "Unprotected, the copy is a suggested Delete")

        store.applyFolderRules(rules(protecting: [albums]))
        let review = DeduplicateProtectedReview(cluster: group, store: store)

        XCTAssertTrue(review.isProtected(still), "The review follows the planner, which keeps this still")
        XCTAssertEqual(review.glyph(for: still, decision: .keep), .protected)
        XCTAssertFalse(review.offersDelete(for: still))
        XCTAssertEqual(review.decisionChoices(for: still), [.keep])
        XCTAssertEqual(review.effectiveDecision(for: still, in: group, decisions: store.decisions), .keep)
        XCTAssertFalse(store.isProtected(path: still.path), "It is not itself in a protected folder")
        XCTAssertFalse(review.isProtected(keeperB))
        store.setDecision(.delete, forPath: still.path)
        XCTAssertEqual(store.decisions.byPath[still.path], .keep)
        XCTAssertFalse(store.currentDeletionPlan().items.contains { $0.path == still.path })
    }

    // AGENTS-INVARIANT: 35
    func testVoiceOverNamesTheProtectedFolderNotTheFilesParent() async throws {
        let nested = PhotoCandidate(path: "/dest/Albums/2019/Day 1/n.jpg", size: 100, modificationTime: 0)
        let still = PhotoCandidate(
            path: "/dest/x/IMG_2.HEIC", size: 10, modificationTime: 0,
            isLivePhotoStill: true, pairedPath: "/dest/Albums/IMG_2.MOV"
        )
        let group = cluster(members: [keeperA, nested])
        let pairGroup = cluster(members: [keeperB, still])
        let store = try await scannedStore([group, pairGroup])
        store.applyFolderRules(rules(protecting: [albums]))

        let review = DeduplicateProtectedReview(cluster: group, store: store)
        XCTAssertEqual(review.protectedFolderName(for: nested), "Albums", "the protected ancestor, not Day 1")
        XCTAssertNil(review.protectedFolderName(for: keeperA))
        XCTAssertEqual(store.protectedFolder(containing: nested.path), albums)

        // Kept only because its movie is protected: no folder to name, so the plain phrase.
        let pairReview = DeduplicateProtectedReview(cluster: pairGroup, store: store)
        XCTAssertEqual(pairReview.protectedFolderName(for: still), "")
        XCTAssertNil(store.protectedFolder(containing: still.path))

        XCTAssertEqual(
            DeduplicateAccessibilityText.memberLabel(
                member: nested, isSuggestedKeeper: false, protectedFolderName: review.protectedFolderName(for: nested)
            ),
            "n, Protected folder Albums, will be kept"
        )
    }

    func testContextMenuHasNoDeleteForAProtectedMember() async throws {
        let store = try await scannedStore([groupA, groupB])
        store.applyFolderRules(rules(protecting: [albums]))
        let review = DeduplicateProtectedReview(cluster: groupA, store: store)

        XCTAssertEqual(review.decisionChoices(for: protectedA), [.keep])
        XCTAssertEqual(review.decisionChoices(for: keeperA), [.keep, .delete])
        XCTAssertFalse(review.decisionChoices(for: protectedA).contains(.delete))
    }

    // AGENTS-INVARIANT: 35
    func testRapidTriageDeleteOnAProtectedMemberDoesNothing() async throws {
        // Quick Review has no Delete button of its own: it accepts the suggestion for a group
        // (`acceptSuggestionsForCluster`) and reads each member through `suggestedDecision`. Both go
        // through the store, which keeps a protected member as Keep. A direct Delete does nothing:
        // no decision, no approval, so the screen can neither show success nor advance a group.
        let store = try await scannedStore([groupA, groupB])
        store.applyFolderRules(rules(protecting: [albums]))
        let approvedBefore = store.approvedClusterIDs
        let decisionsBefore = store.decisions

        store.setDecision(.delete, forPath: protectedA.path)

        XCTAssertEqual(store.decisions, decisionsBefore)
        XCTAssertEqual(store.approvedClusterIDs, approvedBefore)
        XCTAssertEqual(store.suggestedDecision(for: protectedA, in: groupA), .keep)
        XCTAssertEqual(store.suggestedDecision(for: keeperA, in: groupA), .delete, "The other copy is the one suggested for removal")

        store.acceptSuggestionsForCluster(groupA)
        XCTAssertNotEqual(store.decisions.byPath[protectedA.path], .delete)
        XCTAssertFalse(store.currentDeletionPlan().items.contains { $0.path == protectedA.path })
    }

    // MARK: - Protect This Folder

    func testProtectThisFolderTargetsTheParentFolderInsideTheRoot() {
        XCTAssertEqual(
            DeduplicateProtectedReview.protectThisFolderTarget(forFile: "/dest/Albums/a-prot.jpg", root: root)?.path,
            "/dest/Albums"
        )
        XCTAssertEqual(
            DeduplicateProtectedReview.protectThisFolderTarget(forFile: "/dest/Albums/2019/Trip/a.jpg", root: root)?.path,
            "/dest/Albums/2019/Trip",
            "Only the file's own folder, not a higher one"
        )
        // A trailing slash or a spare dot component on the root does not matter.
        XCTAssertEqual(
            DeduplicateProtectedReview.protectThisFolderTarget(forFile: "/dest/Albums/a.jpg", root: "/dest/")?.path,
            "/dest/Albums"
        )
        // A file outside the root has no folder to offer.
        XCTAssertNil(DeduplicateProtectedReview.protectThisFolderTarget(forFile: "/elsewhere/Albums/a.jpg", root: root))
        // A folder next door whose name merely starts like the root's is outside it.
        XCTAssertNil(DeduplicateProtectedReview.protectThisFolderTarget(forFile: "/dest-old/Albums/a.jpg", root: root))
    }

    func testProtectThisFolderIsHiddenForAFileDirectlyInTheRoot() {
        XCTAssertNil(DeduplicateProtectedReview.protectThisFolderTarget(forFile: "/dest/a.jpg", root: root))
        XCTAssertNil(DeduplicateProtectedReview.protectThisFolderTarget(forFile: "/dest/a.jpg", root: "/dest/"))
        // No folder chosen yet: nothing to offer.
        XCTAssertNil(DeduplicateProtectedReview.protectThisFolderTarget(forFile: "/dest/Albums/a.jpg", root: ""))
        XCTAssertNil(DeduplicateProtectedReview.protectThisFolderTarget(forFile: "/dest/Albums/a.jpg", root: "  "))
    }

    func testProtectThisFolderIsNotOfferedForAMemberThatIsAlreadyProtected() async throws {
        let store = try await scannedStore([groupA, groupB])
        store.applyFolderRules(rules(protecting: [albums]))
        let review = DeduplicateProtectedReview(cluster: groupA, store: store)

        XCTAssertNil(review.protectThisFolderTarget(for: protectedA, root: root), "Its folder is already protected")
        XCTAssertEqual(review.protectThisFolderTarget(for: keeperA, root: root)?.path, "/dest/x")
        XCTAssertNil(review.protectThisFolderTarget(for: keeperA, root: ""))
    }

    // MARK: - Footer

    // AGENTS-INVARIANT: 35
    func testFooterShowsTheKeptNoteOnlyWhenTheCountIsNotZero() async throws {
        XCTAssertNil(DeduplicateView.protectedKeptLine(count: 0))
        XCTAssertEqual(
            DeduplicateView.protectedKeptLine(count: 1),
            "1 file was kept because of your protected folders."
        )
        XCTAssertEqual(
            DeduplicateView.protectedKeptLine(count: 3),
            "3 files were kept because of your protected folders."
        )
        XCTAssertEqual(DeduplicateView.protectedKeptLine(count: 3), ProtectedFoldersCopy.keptNote(count: 3))

        // A unit whose partner is protected: scan with no protection (the scan seeds Delete for the
        // extra copy of a Live Photo still), then protect the folder that holds the movie the still
        // is paired with. The review now reads that still as Keep (D-PRF-140), exactly like a member
        // inside the folder, so the plan's own `protectedKeptCount` sees no Delete. The footer
        // counts it anyway, by comparing with the unprotected plan (D-PRF-144).
        let keptStill = PhotoCandidate(path: "/dest/keep/IMG_1.HEIC", size: 10, modificationTime: 0)
        let pairedStill = PhotoCandidate(
            path: "/dest/other/IMG_1.HEIC",
            size: 10,
            modificationTime: 0,
            isLivePhotoStill: true,
            pairedPath: "/dest/Albums/IMG_1.MOV"
        )
        let live = cluster(members: [keptStill, pairedStill])
        let store = try await scannedStore([live, groupB])
        store.approveCluster(live.id)
        XCTAssertEqual(
            Set(store.reviewedDeletionPlan().items.map(\.path)),
            [pairedStill.path],
            "premise: without protection the extra still is planned"
        )
        store.applyFolderRules(rules(protecting: [albums]))
        let plan = store.reviewedDeletionPlan()
        XCTAssertTrue(plan.items.isEmpty)
        XCTAssertEqual(store.decisions.byPath[pairedStill.path], .keep, "Reconciled, like a member inside the folder")
        XCTAssertEqual(plan.protectedKeptCount, 0, "The planner saw no Delete to refuse")
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 1, "Without protection this still would go")

        // Protecting a member's own folder after the scan reconciles the seeded Delete to Keep.
        let seeded = try await scannedStore([groupA, groupB])
        seeded.approveCluster(groupA.id)
        seeded.applyFolderRules(rules(protecting: [albums]))
        XCTAssertEqual(seeded.reviewedDeletionPlan().protectedKeptCount, 0)
        XCTAssertEqual(seeded.reviewedProtectionKeptCount(), 1)
    }

    func testFooterNoteSitsBesideTheEditedVersionsLine() {
        XCTAssertEqual(DeduplicateView.keptNotes(editedVersionsKept: 0, protectedKept: 0), [])

        let both = DeduplicateView.keptNotes(editedVersionsKept: 2, protectedKept: 3)
        XCTAssertEqual(both.map(\.text), [
            "2 edited versions kept",
            "3 files were kept because of your protected folders.",
        ])
        XCTAssertEqual(both.map(\.accessibilityIdentifier), [nil, AccessibilityIdentifiers.dedupeProtectedKeptNote])

        let onlyProtected = DeduplicateView.keptNotes(editedVersionsKept: 0, protectedKept: 1)
        XCTAssertEqual(onlyProtected.map(\.text), ["1 file was kept because of your protected folders."])
        XCTAssertEqual(onlyProtected.first?.accessibilityIdentifier, "dedupeProtectedKeptNote")

        let onlyEdited = DeduplicateView.keptNotes(editedVersionsKept: 1, protectedKept: 0)
        XCTAssertEqual(onlyEdited.map(\.text), ["1 edited version kept"])
        XCTAssertNil(onlyEdited.first?.accessibilityIdentifier)
    }

    // MARK: - Files kept because of protection (chronoframe-planning#109)

    /// Protection is on before the scan, so the seeded suggestions already keep the protected copy
    /// and remove the other one. The footer must still say protection kept a file.
    // AGENTS-INVARIANT: 35
    func testFooterCountsTheCopyProtectionKeptAfterAcceptIdenticalCopies() async throws {
        let store = try await scannedStore([groupA, groupB], protecting: [albums])
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 0, "Nothing is accepted yet")

        store.acceptSuggestions(in: .identical)

        XCTAssertEqual(Set(store.reviewedDeletionPlan().items.map(\.path)), [keeperA.path, dupB.path])
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 1)
        XCTAssertEqual(
            DeduplicateView.protectedKeptLine(count: store.reviewedProtectionKeptCount()),
            "1 file was kept because of your protected folders."
        )
    }

    // AGENTS-INVARIANT: 35
    func testFooterCountsTheCopyProtectionKeptAfterAcceptAndNext() async throws {
        let store = try await scannedStore([groupA, groupB], protecting: [albums])

        store.acceptSuggestionsForCluster(groupB)
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 0, "Protection did nothing in this group")

        store.acceptSuggestionsForCluster(groupA)
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 1)
    }

    // AGENTS-INVARIANT: 35
    func testNothingIsCountedWhenTheSameFileGoesWithOrWithoutProtection() async throws {
        // The protected copy is already the suggested keeper.
        let group = cluster(members: [protectedA, keeperA])
        let store = try await scannedStore([group, groupB], protecting: [albums])
        store.acceptSuggestions(in: .identical)

        XCTAssertEqual(Set(store.reviewedDeletionPlan().items.map(\.path)), [keeperA.path, dupB.path])
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 0)
    }

    /// Keep All is the person's own choice: the files would have stayed without protection too.
    // AGENTS-INVARIANT: 35
    func testKeepAllIsNotCountedAsKeptByProtection() async throws {
        let store = try await scannedStore([groupA, groupB], protecting: [albums])

        store.keepAllInCluster(groupA)

        XCTAssertTrue(store.reviewedDeletionPlan().items.isEmpty)
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 0)
    }

    /// Protecting a folder during the review turns its Delete into Keep; that file is counted.
    // AGENTS-INVARIANT: 35
    func testProtectingAFolderDuringTheReviewCountsWhatItNowKeeps() async throws {
        let store = try await scannedStore([groupA, groupB])
        store.acceptSuggestionsForCluster(groupA)
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 0)

        store.applyFolderRules(rules(protecting: [albums]))

        XCTAssertTrue(store.reviewedDeletionPlan().items.isEmpty)
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 1)

        store.applyFolderRules(rules(protecting: []))
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 0, "The count follows the folder list")
    }

    // MARK: - Removal paused (chronoframe-planning#110)

    /// Accepted groups and a blocked plan: the footer says removal is paused, not that nothing is
    /// selected yet or that a suggestion still has to be accepted.
    // AGENTS-INVARIANT: 35
    func testBlockedFooterSaysRemovalIsPausedAfterGroupsWereAccepted() async throws {
        let store = try await scannedStore([groupA, groupB])
        store.applyFolderRules(ResolvedDeduplicateFolderRules(
            protectedFolders: [albums],
            preferredFolders: [],
            problems: [.protectedFolderMissing(relativePath: "Albums")]
        ))
        store.acceptSuggestions(in: .identical)
        let plan = store.reviewedDeletionPlan()
        XCTAssertTrue(plan.items.isEmpty, "premise: a blocked plan is empty")

        let paused = store.protectionBlock != nil
        XCTAssertEqual(
            DeduplicateView.commitFooterTitle(fileCount: plan.count, hardDelete: false, isRemovalPaused: paused),
            "Removal is paused"
        )
        XCTAssertEqual(
            DeduplicateView.commitFooterDetail(byteCount: plan.totalBytes, hardDelete: false, isRemovalPaused: paused),
            "Your choices are kept."
        )
        let safety = TrustProofModel.deduplicateSafetySummary(
            reviewedGroups: store.reviewedClusters.count,
            unreviewedGroups: 0,
            willDeleteCount: plan.count,
            isRemovalPaused: paused
        )
        XCTAssertFalse(safety.contains { $0.id == "reviewed_only" }, "No \"groups will be processed\" while paused")
        XCTAssertTrue(safety.contains { $0.id == "trash_only" })
    }

    /// "Show Protected Folders" pauses the review, the start screen's card removes the entry, and the
    /// review resumes where it was.
    // AGENTS-INVARIANT: 35
    func testAReviewLeftToFixTheFoldersResumesWithItsChoices() async throws {
        let store = try await scannedStore([groupA, groupB], protecting: [albums])
        store.applyFolderRules(ResolvedDeduplicateFolderRules(
            protectedFolders: [albums],
            preferredFolders: [],
            problems: [.protectedFolderMissing(relativePath: "Albums")]
        ))
        store.acceptSuggestions(in: .identical)

        store.pauseReview()
        XCTAssertTrue(store.hasPausedReview)
        store.applyFolderRules(rules(protecting: []))
        XCTAssertNil(store.protectionBlock)
        XCTAssertTrue(store.pausedReviewMatches(configuration: DeduplicateConfiguration(destinationPath: root)))
        store.resumePausedReview()

        XCTAssertEqual(store.status, .readyToReview)
        XCTAssertEqual(store.reviewedClusters.count, 2)
    }

    /// A decision replans only the group it touched, and never a group protection cannot change.
    // AGENTS-INVARIANT: 35
    func testADecisionRecountsOnlyTheGroupItChanged() async throws {
        let keeperC = PhotoCandidate(path: "/dest/x/c-keep.jpg", size: 20, modificationTime: 0)
        let protectedC = PhotoCandidate(path: "/dest/Albums/c-prot.jpg", size: 20, modificationTime: 0)
        let groupC = cluster(members: [keeperC, protectedC])
        let store = try await scannedStore([groupA, groupB, groupC], protecting: [albums])
        store.acceptSuggestions(in: .identical)
        XCTAssertEqual(store.reviewedProtectionKeptCount(reviewedPlan: store.reviewedDeletionPlan()), 2)
        XCTAssertEqual(store.protectionKeptPlannedClusterCount, 2, "Group B has nothing protected")

        store.keepAllInCluster(groupC)
        XCTAssertEqual(store.reviewedProtectionKeptCount(reviewedPlan: store.reviewedDeletionPlan()), 1)
        XCTAssertEqual(store.protectionKeptPlannedClusterCount, 3, "Only group C is planned again")

        store.keepAllInCluster(groupB)
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 1)
        XCTAssertEqual(store.protectionKeptPlannedClusterCount, 3)
    }

    /// Two groups joined by a shared sidecar are counted together: the sidecar goes only when both
    /// of its owners go, so it is counted only once both groups are accepted.
    // AGENTS-INVARIANT: 35
    func testGroupsThatShareASidecarAreCountedTogether() async throws {
        let sidecar = "/dest/Albums/shared.xmp"
        let first = PhotoCandidate(path: "/dest/x/s-dup.jpg", size: 30, modificationTime: 0, sidecarPaths: [sidecar])
        let second = PhotoCandidate(path: "/dest/x/t-dup.jpg", size: 40, modificationTime: 0, sidecarPaths: [sidecar])
        let firstKeeper = PhotoCandidate(path: "/dest/x/s-keep.jpg", size: 30, modificationTime: 0)
        let secondKeeper = PhotoCandidate(path: "/dest/x/t-keep.jpg", size: 40, modificationTime: 0)
        let one = cluster(members: [firstKeeper, first])
        let two = cluster(members: [secondKeeper, second])
        let store = try await scannedStore(
            [one, two],
            protecting: [albums],
            sidecarOwners: [sidecar: [first.path, second.path]]
        )

        store.acceptSuggestionsForCluster(one)
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 1, "The other owner is still unreviewed")
        store.acceptSuggestionsForCluster(two)
        XCTAssertEqual(store.reviewedProtectionKeptCount(), 3, "Both copies and the sidecar")
        XCTAssertEqual(store.protectionKeptPlannedClusterCount, 3, "The two groups are planned together")
    }

    /// The card counts what the footer counts: a suggestion in a group no one has reviewed removes
    /// nothing, so it is not "selected".
    func testPausedCardCountsReviewedGroupsOnly() async throws {
        let store = try await scannedStore([groupA, groupB])
        XCTAssertGreaterThan(store.pendingDeleteCount, 0, "the scan suggests removals")
        XCTAssertEqual(DeduplicateView.pausedReviewMetrics(for: store).map(\.value).prefix(2), ["2", "0"])

        store.acceptSuggestionsForCluster(groupA)
        store.pauseReview()

        let plan = store.reviewedDeletionPlan()
        XCTAssertGreaterThan(plan.count, 0)
        XCTAssertLessThan(plan.count, store.pendingDeleteCount)
        XCTAssertEqual(
            DeduplicateView.pausedReviewMetrics(for: store).map(\.value),
            ["2", "\(plan.count)", DeduplicateByteCount.string(plan.totalBytes)]
        )
    }

    /// While protection blocks removal the plan is empty, so "0 selected · Zero KB recoverable"
    /// would contradict "Your choices are kept." on the paused card.
    // AGENTS-INVARIANT: 35
    func testPausedCardShowsNoRemovalFiguresWhileProtectionBlocksRemoval() async throws {
        let store = try await scannedStore([groupA, groupB])
        store.acceptSuggestions(in: .identical)
        store.pauseReview()
        XCTAssertEqual(
            DeduplicateView.pausedReviewMetrics(for: store).map(\.label),
            ["groups", "selected", "recoverable"]
        )

        store.applyFolderRules(ResolvedDeduplicateFolderRules(
            protectedFolders: [albums],
            preferredFolders: [],
            problems: [.protectedFolderMissing(relativePath: "Albums")]
        ))

        XCTAssertEqual(DeduplicateView.pausedReviewMetrics(for: store).map(\.value), ["2"])
        XCTAssertEqual(DeduplicateView.pausedReviewMetrics(for: store).map(\.label), ["groups"])
    }

    // MARK: - Keeper star

    // AGENTS-INVARIANT: 35
    func testComparisonUsesProtectedKeeperAndFocusedOtherMember() async throws {
        let group = cluster(members: [keeperA, dupB, protectedA])
        let store = try await scannedStore([group])
        store.applyFolderRules(rules(protecting: [albums]))
        let pair = try XCTUnwrap(group.comparisonMembers(focusedPath: dupB.path) {
            store.isSuggestedKeeper($0, in: group)
        })
        XCTAssertEqual(pair.left, protectedA)
        XCTAssertEqual(pair.right, dupB)
        let review = DeduplicateProtectedReview(cluster: group, store: store)
        XCTAssertTrue(review.isSuggestedKeeper(pair.left))
        let quick = QuickReviewScope.comparisonPair(for: group) { store.isSuggestedKeeper($0, in: $1) }
        XCTAssertEqual(quick?.leftPath, pair.left.path)
        XCTAssertEqual(quick?.rightPath, keeperA.path)
    }

    func testSuggestedStarSitsOnTheProtectedMemberOfAnExactGroup() async throws {
        let store = try await scannedStore([groupA, groupB])
        store.applyFolderRules(rules(protecting: [albums]))

        let reviewA = DeduplicateProtectedReview(cluster: groupA, store: store)
        XCTAssertTrue(reviewA.isSuggestedKeeper(protectedA), "The protected copy is the keeper of an exact group")
        XCTAssertFalse(reviewA.isSuggestedKeeper(keeperA), "The clusterer's pick gives way to it")

        // A group with no protected copy still follows the clusterer.
        let reviewB = DeduplicateProtectedReview(cluster: groupB, store: store)
        XCTAssertTrue(reviewB.isSuggestedKeeper(keeperB))
        XCTAssertFalse(reviewB.isSuggestedKeeper(dupB))

        // A near-duplicate group is never re-ranked by protection.
        let near = cluster(kind: .nearDuplicate, members: [keeperA, protectedA])
        let reviewNear = DeduplicateProtectedReview(cluster: near, store: store)
        XCTAssertTrue(reviewNear.isSuggestedKeeper(keeperA))
        XCTAssertFalse(reviewNear.isSuggestedKeeper(protectedA))
    }

    func testReviewBindsTheProtectionOncePerMember() async throws {
        let store = try await scannedStore([groupA, groupB])
        store.applyFolderRules(rules(protecting: [albums]))
        var asked: [String] = []
        let review = DeduplicateProtectedReview(
            cluster: groupA,
            isProtected: { asked.append($0); return store.isProtected(path: $0) },
            isSuggestedKeeper: { store.isSuggestedKeeper($0, in: self.groupA) }
        )
        let afterBuild = asked.count
        XCTAssertEqual(afterBuild, groupA.members.count)
        _ = review.isProtected(protectedA)
        _ = review.effectiveDecision(for: protectedA, in: groupA, decisions: store.decisions)
        _ = review.glyph(for: keeperA, decision: .keep)
        XCTAssertEqual(asked.count, afterBuild, "Reading rows after the build asks nothing more of the store")
    }
}
