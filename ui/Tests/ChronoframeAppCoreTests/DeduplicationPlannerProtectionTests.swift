import Foundation
import XCTest
@testable import ChronoframeCore

/// Protected folders (INV-35, working id): a path inside a protected folder is
/// never a Deduplicate mutation target, and a high-confidence exact group with
/// a protected copy keeps the protected copy and removes the others.
final class DeduplicationPlannerProtectionTests: XCTestCase {
    private let protectedRoot = "/lib/Protected"

    // MARK: Never a target

    // AGENTS-INVARIANT: 35
    func testProtectedMemberMarkedDeleteIsNeverInThePlan() {
        let kept = candidate("/lib/keep/1.jpg")
        let protectedCopy = candidate("/lib/Protected/1.jpg")
        let other = candidate("/lib/other/1.jpg")
        let group = cluster([kept, protectedCopy, other])
        let decisions = DedupeDecisions(byPath: [
            kept.path: .keep, protectedCopy.path: .delete, other.path: .delete,
        ])

        let plan = makePlan(decisions: decisions, clusters: [group])

        XCTAssertEqual(plan.items.map(\.path), [other.path])
        XCTAssertFalse(plan.items.contains { $0.path == protectedCopy.path })
    }

    // AGENTS-INVARIANT: 35
    func testProtectedMemberInANestedSubfolderIsNeverInThePlan() {
        let kept = candidate("/lib/keep/1.jpg")
        let nested = candidate("/lib/Protected/2019/Trip/Day 1/1.jpg")
        let group = cluster([kept, nested])
        let decisions = DedupeDecisions(byPath: [kept.path: .keep, nested.path: .delete])

        let plan = makePlan(decisions: decisions, clusters: [group])

        XCTAssertEqual(plan.items.map(\.path), [])
    }

    func testSiblingFolderWithASharedPrefixIsStillPlanned() {
        let kept = candidate("/lib/keep/1.jpg")
        let sibling = candidate("/lib/Album2/1.jpg")
        let group = cluster([kept, sibling])
        let decisions = DedupeDecisions(byPath: [kept.path: .keep, sibling.path: .delete])

        let plan = makePlan(decisions: decisions, clusters: [group], protected: ["/lib/Album"])

        XCTAssertEqual(plan.items.map(\.path), [sibling.path])
        XCTAssertEqual(plan.protectedKeptCount, 0)
    }

    // AGENTS-INVARIANT: 35
    // AGENTS-INVARIANT: 14
    func testProtectedMemberIsNeverAFanoutPartner() {
        // The Live Photo still in the plain folder owns a MOV inside the protected folder.
        // The kept still owns its own MOV, so without protection the MOV would be added.
        let still = candidate(
            "/lib/other/IMG_1.HEIC", pairedPath: "/lib/Protected/IMG_1.MOV", isLivePhotoStill: true
        )
        let keptStill = candidate(
            "/lib/keep/IMG_1.HEIC", pairedPath: "/lib/keep/IMG_1.MOV", isLivePhotoStill: true
        )
        let group = cluster([keptStill, still])
        let decisions = DedupeDecisions(byPath: [keptStill.path: .keep, still.path: .delete])

        let plan = makePlan(decisions: decisions, clusters: [group])

        XCTAssertFalse(plan.items.contains { $0.path == "/lib/Protected/IMG_1.MOV" })
        XCTAssertFalse(plan.items.contains { $0.path == still.path }, "the unit that contains a protected file stays whole")
        XCTAssertEqual(plan.items.map(\.path), [])
    }

    // AGENTS-INVARIANT: 35
    func testPairUnitWithAProtectedHalfIsLeftWholeEvenAcrossFolders() {
        // A RAW+JPEG pair whose halves sit in different folders (hand-built; the detector never pairs across folders).
        let rawKeep = candidate("/lib/keep/1.CR2", isRaw: true)
        let rawCopy = candidate("/lib/a/1.CR2", isRaw: true, pairedPath: "/lib/Protected/1.JPG")
        let jpegKeep = candidate("/lib/keep/1.JPG")
        let jpegProtected = candidate("/lib/Protected/1.JPG", pairedPath: "/lib/a/1.CR2")
        let raws = cluster([rawKeep, rawCopy])
        let jpegs = cluster([jpegKeep, jpegProtected])
        let decisions = DedupeDecisions(byPath: [
            rawKeep.path: .keep, rawCopy.path: .delete,
            jpegKeep.path: .keep, jpegProtected.path: .delete,
        ])

        let plan = makePlan(decisions: decisions, clusters: [raws, jpegs])

        XCTAssertEqual(plan.items.map(\.path), [], "neither half of a unit with a protected half is planned")
        XCTAssertEqual(plan.protectedKeptCount, 2)
    }

    // AGENTS-INVARIANT: 35
    func testSidecarInAProtectedFolderIsNeverAnItem() {
        let kept = candidate("/lib/keep/X.jpg")
        let copy = candidate("/lib/a/X.jpg", sidecarPaths: ["/lib/Protected/X.xmp"])
        let group = cluster([kept, copy])
        let decisions = DedupeDecisions(byPath: [kept.path: .keep, copy.path: .delete])

        let plan = makePlan(decisions: decisions, clusters: [group])

        XCTAssertFalse(plan.items.contains { $0.path == "/lib/Protected/X.xmp" })
        XCTAssertEqual(plan.items.map(\.path), [], "an owner of a protected sidecar stays too")
    }

    // AGENTS-INVARIANT: 35
    func testSidecarSharedWithAProtectedOwnerSurvives() {
        let kept = candidate("/lib/keep/X.jpg")
        let copy = candidate("/lib/a/X.jpg", sidecarPaths: ["/lib/a/X.xmp"])
        let protectedOwner = candidate("/lib/Protected/X.heic", sidecarPaths: ["/lib/a/X.xmp"])
        let group = cluster([kept, copy, protectedOwner])
        let decisions = DedupeDecisions(byPath: [
            kept.path: .keep, copy.path: .delete, protectedOwner.path: .delete,
        ])

        let plan = makePlan(
            decisions: decisions,
            clusters: [group],
            sidecarOwners: ["/lib/a/X.xmp": [copy.path, protectedOwner.path]]
        )

        XCTAssertEqual(plan.items.map(\.path), [copy.path])
        XCTAssertFalse(plan.items.contains { $0.path == "/lib/a/X.xmp" }, "a sidecar with a protected owner stays")
    }

    func testProtectedMemberInAnUnreviewedGroupIsStillNotPlanned() {
        // The kept still owns a movie of its own, so fan-out would add the dropped still's movie.
        let kept = candidate("/lib/keep/IMG_3.HEIC", pairedPath: "/lib/keep/IMG_3.MOV", isLivePhotoStill: true)
        let plain = candidate("/lib/x/IMG_3.HEIC")
        // The dropped still's movie is protected and belongs to a group that is not reviewed:
        // that group is not passed to the planner and is not in `fanoutProtectedPaths`.
        let dropped = candidate(
            "/lib/other/IMG_3.HEIC", pairedPath: "/lib/Protected/IMG_3.MOV", isLivePhotoStill: true
        )
        let reviewed = cluster([kept, plain, dropped], keeper: kept)
        let decisions = DedupeDecisions(byPath: [
            kept.path: .keep, plain.path: .delete, dropped.path: .delete,
        ])

        // Premise: with no protection the dropped still and its movie are both planned.
        let unprotected = makePlan(decisions: decisions, clusters: [reviewed], protected: [])
        XCTAssertEqual(
            Set(unprotected.items.map(\.path)),
            [plain.path, dropped.path, "/lib/Protected/IMG_3.MOV"],
            "premise: without protection the movie is a fan-out partner"
        )

        let plan = makePlan(decisions: decisions, clusters: [reviewed])

        XCTAssertEqual(plan.items.map(\.path), [plain.path])
        XCTAssertFalse(plan.items.contains { $0.path == "/lib/Protected/IMG_3.MOV" })
        XCTAssertFalse(plan.items.contains { $0.path.hasPrefix("/lib/Protected/") })
        XCTAssertFalse(plan.items.contains { $0.path == dropped.path }, "the still stays because its movie is protected")
        XCTAssertEqual(plan.protectedKeptCount, 1, "only the still: the movie is not a cluster member that a Delete reached")
    }

    // MARK: Exact groups

    // AGENTS-INVARIANT: 35
    func testExactGroupWithAProtectedCopyRemovesOnlyTheUnprotectedCopies() {
        let first = candidate("/lib/x/1.jpg")
        let protectedCopy = candidate("/lib/Protected/1.jpg")
        let second = candidate("/lib/y/1.jpg")
        let group = cluster([first, protectedCopy, second], keeper: first)

        let plan = makePlan(decisions: DedupeDecisions(), clusters: [group])

        XCTAssertEqual(plan.items.map(\.path), [first.path, second.path])
        XCTAssertEqual(plan.protectedKeptCount, 1, "the protected copy would otherwise have been removed")
    }

    // AGENTS-INVARIANT: 35
    func testExactGroupWithTwoProtectedCopiesKeepsBoth() {
        let protectedA = candidate("/lib/Protected/a/1.jpg")
        let protectedB = candidate("/lib/Protected/b/1.jpg")
        let plain = candidate("/lib/x/1.jpg")
        let group = cluster([plain, protectedA, protectedB], keeper: plain)

        let plan = makePlan(decisions: DedupeDecisions(), clusters: [group])

        XCTAssertEqual(plan.items.map(\.path), [plain.path])
        XCTAssertEqual(plan.protectedKeptCount, 2)
    }

    func testExplicitKeepOnAnUnprotectedCopyBeatsTheProtectedKeeperRule() {
        let protectedCopy = candidate("/lib/Protected/1.jpg")
        let chosen = candidate("/lib/x/1.jpg")
        let other = candidate("/lib/y/1.jpg")
        let group = cluster([protectedCopy, chosen, other], keeper: other)
        let decisions = DedupeDecisions(byPath: [chosen.path: .keep])

        let plan = makePlan(decisions: decisions, clusters: [group])

        XCTAssertEqual(plan.items.map(\.path), [other.path])
    }

    func testProtectedKeeperRuleIgnoresTheSuggestedKeeper() {
        let protectedCopy = candidate("/lib/Protected/1.jpg")
        let suggested = candidate("/lib/x/1.jpg")
        let other = candidate("/lib/y/1.jpg")
        let group = cluster([protectedCopy, suggested, other], keeper: suggested)

        let plan = makePlan(decisions: DedupeDecisions(), clusters: [group])

        XCTAssertEqual(plan.items.map(\.path), [suggested.path, other.path])
    }

    // AGENTS-INVARIANT: 14
    func testProtectedKeeperDoesNotAutoRemoveACopyThatOwnsAPartnerWhenTheProtectedCopyHasNone() {
        let protectedCopy = candidate("/lib/Protected/X.jpg")
        let paired = candidate("/lib/z/X.jpg", pairedPath: "/lib/z/X.dng")
        let lone = candidate("/lib/a/X.jpg")
        let group = cluster([protectedCopy, paired, lone], keeper: lone)

        let plan = makePlan(decisions: DedupeDecisions(), clusters: [group])

        XCTAssertEqual(plan.items.map(\.path), [lone.path])
        XCTAssertFalse(plan.items.contains { $0.path == paired.path || $0.path == "/lib/z/X.dng" })
    }

    // AGENTS-INVARIANT: 14
    func testProtectedKeeperRemovesAPairedCopyWhenTheProtectedCopyHasItsOwnPartner() {
        let protectedCopy = candidate("/lib/Protected/X.jpg", pairedPath: "/lib/Protected/X.dng")
        let paired = candidate("/lib/z/X.jpg", pairedPath: "/lib/z/X.dng")
        let lone = candidate("/lib/a/X.jpg")
        let group = cluster([protectedCopy, paired, lone], keeper: paired)

        let plan = makePlan(decisions: DedupeDecisions(), clusters: [group])

        // The RAW partner of the removed copy is not a duplicate, so it stays (INV-14).
        XCTAssertEqual(plan.items.map(\.path), [lone.path, paired.path])
        XCTAssertFalse(plan.items.contains { $0.path == "/lib/Protected/X.jpg" || $0.path == "/lib/Protected/X.dng" })
    }

    // AGENTS-INVARIANT: 31
    func testProtectedKeeperNeverSelectsAnEditedVariant() {
        let protectedCopy = candidate("/lib/Protected/IMG_1.jpg")
        let original = candidate("/lib/x/IMG_1.jpg")
        var variant = candidate("/lib/x/IMG_1-edited.jpg")
        variant.isProtectedEditedVariant = true
        let group = cluster([protectedCopy, original, variant], keeper: original)

        let plan = makePlan(decisions: DedupeDecisions(), clusters: [group])

        XCTAssertEqual(plan.items.map(\.path), [original.path])
        XCTAssertFalse(plan.items.contains { $0.path == variant.path })
    }

    func testProtectedKeeperRuleAppliesToExactVideoGroups() {
        let protectedClip = candidate("/lib/Protected/clip.mp4", mediaKind: .video)
        let first = candidate("/lib/x/clip.mp4", mediaKind: .video)
        let second = candidate("/lib/y/clip.mp4", mediaKind: .video)
        let group = cluster([protectedClip, first, second], keeper: first)

        let plan = makePlan(decisions: DedupeDecisions(), clusters: [group])

        XCTAssertEqual(plan.items.map(\.path), [first.path, second.path])
        XCTAssertTrue(plan.items.allSatisfy { $0.mediaKind == .video })
    }

    // MARK: Not exact

    // AGENTS-INVARIANT: 6
    // AGENTS-INVARIANT: 35
    func testNearDuplicateGroupWithAProtectedMemberSelectsNothingAutomatically() {
        // A perceptual video group is never automatic (INV-06): protection adds nothing.
        let protectedClip = candidate("/lib/Protected/clip.mp4", mediaKind: .video)
        let first = candidate("/lib/x/clip.mp4", mediaKind: .video)
        let second = candidate("/lib/y/clip.mp4", mediaKind: .video)
        let videos = cluster([first, protectedClip, second], kind: .nearDuplicate, keeper: first)
        XCTAssertEqual(makePlan(decisions: DedupeDecisions(), clusters: [videos]).items.map(\.path), [])

        // A high-confidence near-duplicate photo group keeps today's rule: the protected-keeper rule never runs.
        let keeper = candidate("/lib/x/1.jpg")
        let protectedPhoto = candidate("/lib/Protected/1.jpg")
        let other = candidate("/lib/y/1.jpg")
        let photos = cluster([keeper, protectedPhoto, other], kind: .nearDuplicate, keeper: keeper)
        let plan = makePlan(decisions: DedupeDecisions(), clusters: [photos])
        XCTAssertEqual(plan.items.map(\.path), [other.path], "the suggested keeper stays; only the usual non-keeper goes")
    }

    func testMediumConfidenceGroupWithAProtectedMemberKeepsTheDefaults() {
        let protectedCopy = candidate("/lib/Protected/1.jpg")
        let first = candidate("/lib/x/1.jpg")
        let second = candidate("/lib/y/1.jpg")
        let group = cluster([first, protectedCopy, second], confidence: .medium, keeper: first)

        let untouched = makePlan(decisions: DedupeDecisions(), clusters: [group])
        XCTAssertEqual(untouched.items.map(\.path), [], "a medium group selects nothing automatically")

        let explicit = makePlan(
            decisions: DedupeDecisions(byPath: [second.path: .delete, protectedCopy.path: .delete]),
            clusters: [group]
        )
        XCTAssertEqual(explicit.items.map(\.path), [second.path])
    }

    // MARK: Rail and counts

    // AGENTS-INVARIANT: 32
    func testGroupWithAProtectedMemberIsNeverEmptiedAndNeverSkippedAsAllDelete() {
        let protectedCopy = candidate("/lib/Protected/1.jpg")
        let first = candidate("/lib/x/1.jpg")
        let second = candidate("/lib/y/1.jpg")
        let group = cluster([protectedCopy, first, second])
        let decisions = DedupeDecisions(byPath: [
            protectedCopy.path: .delete, first.path: .delete, second.path: .delete,
        ])

        let plan = makePlan(decisions: decisions, clusters: [group])

        // The protected file is forced to Keep, so the group is not "all Delete": the rest is planned.
        XCTAssertEqual(plan.items.map(\.path), [first.path, second.path])
        XCTAssertFalse(plan.items.contains { $0.path == protectedCopy.path })
    }

    func testAllMembersProtectedProducesNoItems() {
        let a = candidate("/lib/Protected/a/1.jpg")
        let b = candidate("/lib/Protected/b/1.jpg")
        let group = cluster([a, b])

        let plan = makePlan(decisions: DedupeDecisions(), clusters: [group])

        XCTAssertEqual(plan.items.map(\.path), [])
        XCTAssertEqual(plan.protectedKeptCount, 1, "only the copy that would have been removed is counted")
    }

    func testProtectedKeptCountCountsRefusedDeletes() {
        let kept = candidate("/lib/keep/1.jpg")
        let a = candidate("/lib/Protected/a/1.jpg")
        let b = candidate("/lib/Protected/b/1.jpg")
        let group = cluster([kept, a, b])
        let decisions = DedupeDecisions(byPath: [kept.path: .keep, a.path: .delete, b.path: .delete])

        let plan = makePlan(decisions: decisions, clusters: [group])

        XCTAssertEqual(plan.items.map(\.path), [])
        XCTAssertEqual(plan.protectedKeptCount, 2)
    }

    func testProtectedKeptCountCountsAUnitMemberKeptBecauseItsPartnerIsProtected() {
        let still = candidate(
            "/lib/other/IMG_1.HEIC", pairedPath: "/lib/Protected/IMG_1.MOV", isLivePhotoStill: true
        )
        let keptStill = candidate("/lib/keep/IMG_1.HEIC")
        let group = cluster([keptStill, still])
        let decisions = DedupeDecisions(byPath: [keptStill.path: .keep, still.path: .delete])

        let plan = makePlan(decisions: decisions, clusters: [group])

        XCTAssertEqual(plan.items.map(\.path), [])
        XCTAssertEqual(plan.protectedKeptCount, 1, "the still stays because its movie is protected")
    }

    func testProtectedKeptCountIgnoresFilesThatWereKeepAnyway() {
        let protectedCopy = candidate("/lib/Protected/1.jpg")
        let other = candidate("/lib/x/1.jpg")
        let group = cluster([protectedCopy, other], keeper: protectedCopy)

        let plan = makePlan(decisions: DedupeDecisions(), clusters: [group])

        XCTAssertEqual(plan.items.map(\.path), [other.path])
        XCTAssertEqual(plan.protectedKeptCount, 0, "the protected copy was the keeper anyway")
    }

    func testProtectedKeptCountIsZeroWithoutProtection() {
        let kept = candidate("/lib/Protected/keep.jpg")
        let copy = candidate("/lib/Protected/copy.jpg")
        let group = cluster([kept, copy])
        let decisions = DedupeDecisions(byPath: [kept.path: .keep, copy.path: .delete])

        let plan = makePlan(decisions: decisions, clusters: [group], protected: [])

        XCTAssertEqual(plan.items.map(\.path), [copy.path])
        XCTAssertEqual(plan.protectedKeptCount, 0)
    }

    // MARK: Previews equal plans

    // AGENTS-INVARIANT: 35
    func testSuggestedDecisionsNeverMarkAProtectedPathDelete() {
        let protectedCopy = candidate("/lib/Protected/1.jpg")
        let keeper = candidate("/lib/x/1.jpg")
        let exact = cluster([keeper, protectedCopy], keeper: keeper)

        let nearKeeper = candidate("/lib/x/2.jpg")
        let nearProtected = candidate("/lib/Protected/2.jpg")
        let near = cluster([nearKeeper, nearProtected], kind: .nearDuplicate, confidence: .medium, keeper: nearKeeper)

        let still = candidate("/lib/other/IMG_1.HEIC", pairedPath: "/lib/Protected/IMG_1.MOV", isLivePhotoStill: true)
        let keptStill = candidate("/lib/keep/IMG_1.HEIC")
        let unit = cluster([keptStill, still], keeper: keptStill)

        let decisions = DeduplicationPlanner.suggestedDecisions(
            for: [exact, near, unit],
            configuration: configuration(protected: [protectedRoot])
        )

        XCTAssertEqual(decisions.decision(for: protectedCopy.path), .keep)
        XCTAssertEqual(decisions.decision(for: nearProtected.path), .keep)
        XCTAssertEqual(decisions.decision(for: still.path), .keep, "a unit that contains a protected file is never suggested for removal")
        XCTAssertEqual(decisions.decision(for: keeper.path), .delete, "the protected copy is the keeper")
        for (path, decision) in decisions.byPath where DeduplicationProtection(folders: [protectedRoot]).contains(path) {
            XCTAssertEqual(decision, .keep, path)
        }
    }

    func testSuggestedDecisionsAndPlanAgreeForEveryFixture() {
        for (name, fixture) in previewFixtures() {
            let config = configuration(protected: [protectedRoot])
            let automatic = DeduplicationPlanner.plan(
                decisions: DedupeDecisions(), clusters: fixture, configuration: config,
                snapshot: testScanSnapshot(for: fixture)
            )
            let viaSuggestions = DeduplicationPlanner.plan(
                decisions: DeduplicationPlanner.suggestedDecisions(for: fixture, configuration: config),
                clusters: fixture, configuration: config, snapshot: testScanSnapshot(for: fixture)
            )
            let viaAutomatic = DeduplicationPlanner.plan(
                decisions: DeduplicationPlanner.automaticDecisions(for: fixture, configuration: config),
                clusters: fixture, configuration: config, snapshot: testScanSnapshot(for: fixture)
            )
            // The protected-kept count is a footer figure that depends on which decisions were
            // explicit, so the comparison is on the items and the edited-version count.
            XCTAssertEqual(itemsSignature(viaSuggestions), itemsSignature(automatic), name)
            XCTAssertEqual(itemsSignature(viaAutomatic), itemsSignature(automatic), name)
        }
    }

    func testAutomaticDecisionsRespectProtection() {
        let protectedCopy = candidate("/lib/Protected/1.jpg")
        let keeper = candidate("/lib/x/1.jpg")
        let exact = cluster([keeper, protectedCopy], keeper: keeper)
        let mediumProtected = candidate("/lib/Protected/2.jpg")
        let mediumOther = candidate("/lib/x/2.jpg")
        let medium = cluster([mediumOther, mediumProtected], confidence: .medium, keeper: mediumOther)

        let decisions = DeduplicationPlanner.automaticDecisions(
            for: [exact, medium], configuration: configuration(protected: [protectedRoot])
        )

        XCTAssertEqual(decisions.decision(for: protectedCopy.path), .keep)
        XCTAssertEqual(decisions.decision(for: keeper.path), .delete)
        XCTAssertNil(decisions.decision(for: mediumProtected.path), "a medium group is not part of the automatic selection")
        XCTAssertNil(decisions.decision(for: mediumOther.path))
    }

    // MARK: Tripwire and baseline

    // AGENTS-INVARIANT: 35
    func testSweepRemovesAProtectedItemAndItsWholeMutationUnit() {
        let unit = UUID()
        let protectedItem = item("/lib/Protected/a.jpg", unit: unit)
        let partner = item("/lib/b/a.dng", unit: unit)
        let unrelated = item("/lib/c/z.jpg")
        let otherUnitA = item("/lib/d/q.jpg", unit: UUID())
        let items = Dictionary(uniqueKeysWithValues: [protectedItem, partner, unrelated, otherUnitA].map { ($0.path, $0) })

        let swept = DeduplicationPlanner.removingProtectedUnits(
            items, DeduplicationProtection(folders: [protectedRoot])
        )

        XCTAssertEqual(Set(swept.keys), [unrelated.path, otherUnitA.path])
    }

    func testSweepRemovesASidecarWhoseOwnerWasRemoved() {
        let unit = UUID()
        let protectedItem = item("/lib/Protected/a.jpg", unit: unit)
        let partner = item("/lib/b/a.dng", unit: unit)
        // The sidecar belongs to the partner that the unit sweep removes: removal repeats to a fixpoint.
        let sidecarOfPartner = item("/lib/b/a.xmp", owners: [partner.path])
        let sidecarOfOther = item("/lib/c/z.xmp", owners: ["/lib/c/z.jpg"])
        let items = Dictionary(
            uniqueKeysWithValues: [protectedItem, partner, sidecarOfPartner, sidecarOfOther].map { ($0.path, $0) }
        )

        let swept = DeduplicationPlanner.removingProtectedUnits(
            items, DeduplicationProtection(folders: [protectedRoot])
        )

        XCTAssertEqual(Set(swept.keys), [sidecarOfOther.path])
    }

    func testSweepLeavesAnUnprotectedPlanUntouched() {
        let unit = UUID()
        let items = Dictionary(uniqueKeysWithValues: [
            item("/lib/a/1.jpg", unit: unit), item("/lib/a/1.dng", unit: unit),
            item("/lib/b/2.xmp", owners: ["/lib/b/2.jpg"]), item("/lib/c/3.jpg"),
        ].map { ($0.path, $0) })

        let swept = DeduplicationPlanner.removingProtectedUnits(
            items, DeduplicationProtection(folders: [protectedRoot])
        )
        let sweptWithNoProtection = DeduplicationPlanner.removingProtectedUnits(items, .none)

        XCTAssertEqual(swept, items)
        XCTAssertEqual(sweptWithNoProtection, items)
    }

    /// The review reads `protectedKeepPaths` to show what is kept; it must be the set `plan` keeps.
    // AGENTS-INVARIANT: 35
    func testProtectedKeepPathsAreExactlyTheMembersThePlanForcesToKeep() {
        let keep = candidate("/lib/keep/1.jpg")
        let inFolder = candidate("/lib/Protected/1.jpg")
        let partnerProtected = candidate("/lib/other/IMG_1.HEIC", pairedPath: "/lib/Protected/IMG_1.MOV", isLivePhotoStill: true)
        let ownsProtectedSidecar = candidate("/lib/a/X.jpg", sidecarPaths: ["/lib/Protected/X.xmp"])
        let sharedOwnerCopy = candidate("/lib/a/Y.jpg", sidecarPaths: ["/lib/a/Y.xmp"])
        let sharedOwnerProtected = candidate("/lib/Protected/Y.heic", sidecarPaths: ["/lib/a/Y.xmp"])
        let plain = candidate("/lib/b/plain.jpg")
        let groups = [
            cluster([keep, inFolder, partnerProtected]),
            cluster([candidate("/lib/keep/2.jpg"), ownsProtectedSidecar, plain]),
            cluster([candidate("/lib/keep/3.jpg"), sharedOwnerCopy, sharedOwnerProtected]),
        ]
        let owners = ["/lib/a/Y.xmp": Set([sharedOwnerCopy.path, sharedOwnerProtected.path])]
        let config = configuration(protected: [protectedRoot])
        let snapshot = testScanSnapshot(for: groups, sidecarOwners: owners)

        let kept = DeduplicationPlanner.protectedKeepPaths(in: groups, configuration: config, snapshot: snapshot)

        XCTAssertEqual(
            kept,
            [inFolder.path, partnerProtected.path, ownsProtectedSidecar.path, sharedOwnerProtected.path],
            "A copy that only shares an unprotected sidecar with a protected owner is not forced: its sidecar survives, it does not"
        )
        XCTAssertTrue(
            DeduplicationPlanner.protectedKeepPaths(
                in: groups, configuration: configuration(protected: []), snapshot: snapshot
            ).isEmpty
        )
        // Everyone marked Delete: none of the kept set reaches the plan.
        var all: [String: DedupeDecision] = [:]
        for member in groups.flatMap(\.members) { all[member.path] = .delete }
        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: all), clusters: groups, configuration: config, snapshot: snapshot
        )
        XCTAssertTrue(Set(plan.items.map(\.path)).isDisjoint(with: kept))
    }

    func testEmptyProtectionLeavesEveryPlanUnchanged() {
        for (name, fixture) in baselineFixtures() {
            let withNone = makePlan(
                decisions: fixture.decisions, clusters: fixture.clusters, protected: [],
                sidecarOwners: fixture.sidecarOwners
            )
            let withUnrelatedFolder = makePlan(
                decisions: fixture.decisions, clusters: fixture.clusters, protected: ["/nowhere/Protected"],
                sidecarOwners: fixture.sidecarOwners
            )
            XCTAssertEqual(signature(withNone), signature(withUnrelatedFolder), name)
            XCTAssertEqual(withNone.protectedKeptCount, 0, name)
            XCTAssertEqual(withUnrelatedFolder.protectedKeptCount, 0, name)
            XCTAssertEqual(Set(withNone.items.map(\.path)), fixture.expectedPaths, name)

            // The previews are unchanged too.
            let config = configuration(protected: [])
            let unrelated = configuration(protected: ["/nowhere/Protected"])
            XCTAssertEqual(
                DeduplicationPlanner.suggestedDecisions(for: fixture.clusters, configuration: config).byPath,
                DeduplicationPlanner.suggestedDecisions(for: fixture.clusters, configuration: unrelated).byPath,
                name
            )
            XCTAssertEqual(
                DeduplicationPlanner.automaticDecisions(for: fixture.clusters, configuration: config).byPath,
                DeduplicationPlanner.automaticDecisions(for: fixture.clusters, configuration: unrelated).byPath,
                name
            )
        }
    }

    func testPlanIsDeterministicForTheSameInput() {
        for (name, fixture) in previewFixtures() {
            let first = makePlan(decisions: DedupeDecisions(), clusters: fixture)
            let second = makePlan(decisions: DedupeDecisions(), clusters: fixture)
            XCTAssertEqual(signature(first), signature(second), name)
            XCTAssertEqual(first.items.map(\.path), first.items.map(\.path).sorted(), name)
        }
    }

    // MARK: Fixtures

    private struct Baseline {
        var clusters: [DuplicateCluster]
        var decisions: DedupeDecisions
        var sidecarOwners: [String: Set<String>] = [:]
        var expectedPaths: Set<String>
    }

    /// Scenarios from the group-rail and partner fan-out tests, with the paths they are known to plan.
    private func baselineFixtures() -> [(String, Baseline)] {
        var result: [(String, Baseline)] = []

        // Rail: the same RAW+JPEG folder imported twice, plus a third JPEG copy.
        let rawA = candidate("/lib/A/1.CR2", isRaw: true, pairedPath: "/lib/A/1.JPG")
        let rawB = candidate("/lib/B/1.CR2", isRaw: true, pairedPath: "/lib/B/1.JPG")
        let jpegA = candidate("/lib/A/1.JPG", pairedPath: "/lib/A/1.CR2")
        let jpegB = candidate("/lib/B/1.JPG", pairedPath: "/lib/B/1.CR2")
        let jpegC = candidate("/lib/C/1.JPG")
        result.append(("rail", Baseline(
            clusters: [cluster([rawA, rawB]), cluster([jpegC, jpegA, jpegB])],
            decisions: DedupeDecisions(byPath: [
                rawA.path: .delete, rawB.path: .delete,
                jpegA.path: .delete, jpegB.path: .delete, jpegC.path: .keep,
            ]),
            expectedPaths: [jpegA.path, jpegB.path]
        )))

        // Fan-out: accepting identical copies trashes only the lone JPEG.
        let lone = candidate("/lib/a/X.jpg")
        let paired = candidate("/lib/z/X.jpg", pairedPath: "/lib/z/X.dng")
        result.append(("fanout-lone", Baseline(
            clusters: [cluster([lone, paired], keeper: paired)],
            decisions: DedupeDecisions(),
            expectedPaths: [lone.path]
        )))

        // Fan-out: a Live Photo movie goes only when a kept member owns a movie of its own.
        let keptStill = candidate("/lib/keep/IMG_1.HEIC", pairedPath: "/lib/keep/IMG_1.MOV", isLivePhotoStill: true)
        let droppedStill = candidate("/lib/other/IMG_1.HEIC", pairedPath: "/lib/other/IMG_1.MOV", isLivePhotoStill: true)
        result.append(("fanout-live", Baseline(
            clusters: [cluster([keptStill, droppedStill], keeper: keptStill)],
            decisions: DedupeDecisions(),
            expectedPaths: [droppedStill.path, "/lib/other/IMG_1.MOV"]
        )))

        // Sidecar shared by two deleted owners goes with them.
        let sidecarKeep = candidate("/lib/keep/S.jpg")
        let sidecarCopy = candidate("/lib/a/S.jpg", sidecarPaths: ["/lib/a/S.xmp"])
        result.append(("sidecar", Baseline(
            clusters: [cluster([sidecarKeep, sidecarCopy], keeper: sidecarKeep)],
            decisions: DedupeDecisions(),
            sidecarOwners: ["/lib/a/S.xmp": [sidecarCopy.path]],
            expectedPaths: [sidecarCopy.path, "/lib/a/S.xmp"]
        )))
        return result
    }

    /// Eligible (high-confidence) groups only, so the automatic plan and the previews are comparable.
    private func previewFixtures() -> [(String, [DuplicateCluster])] {
        var result: [(String, [DuplicateCluster])] = []

        let a1 = candidate("/lib/x/1.jpg"), a2 = candidate("/lib/Protected/1.jpg"), a3 = candidate("/lib/y/1.jpg")
        result.append(("protected copy", [cluster([a1, a2, a3], keeper: a1)]))

        let b1 = candidate("/lib/Protected/2.jpg"), b2 = candidate("/lib/Protected/b/2.jpg"), b3 = candidate("/lib/x/2.jpg")
        result.append(("two protected copies", [cluster([b3, b1, b2], keeper: b3)]))

        let c1 = candidate("/lib/Protected/X.jpg")
        let c2 = candidate("/lib/z/X.jpg", pairedPath: "/lib/z/X.dng")
        let c3 = candidate("/lib/a/X.jpg")
        result.append(("carve-out", [cluster([c1, c2, c3], keeper: c3)]))

        let d1 = candidate("/lib/Protected/Y.jpg", pairedPath: "/lib/Protected/Y.dng")
        let d2 = candidate("/lib/z/Y.jpg", pairedPath: "/lib/z/Y.dng")
        let d3 = candidate("/lib/a/Y.jpg")
        result.append(("protected copy with its own partner", [cluster([d1, d2, d3], keeper: d2)]))

        let e1 = candidate("/lib/Protected/IMG_1.jpg")
        let e2 = candidate("/lib/x/IMG_1.jpg")
        var e3 = candidate("/lib/x/IMG_1-edited.jpg")
        e3.isProtectedEditedVariant = true
        result.append(("edited variant", [cluster([e1, e2, e3], keeper: e2)]))

        let f1 = candidate("/lib/other/IMG_2.HEIC", pairedPath: "/lib/Protected/IMG_2.MOV", isLivePhotoStill: true)
        let f2 = candidate("/lib/keep/IMG_2.HEIC", pairedPath: "/lib/keep/IMG_2.MOV", isLivePhotoStill: true)
        result.append(("unit with a protected movie", [cluster([f2, f1], keeper: f2)]))

        let g1 = candidate("/lib/Protected/clip.mp4", mediaKind: .video)
        let g2 = candidate("/lib/x/clip.mp4", mediaKind: .video)
        result.append(("exact video", [cluster([g2, g1], keeper: g2)]))

        let h1 = candidate("/lib/x/h.jpg"), h2 = candidate("/lib/Protected/h.jpg")
        let i1 = candidate("/lib/y/i.jpg"), i2 = candidate("/lib/z/i.jpg")
        result.append(("protection in one of two groups", [
            cluster([h1, h2], keeper: h1), cluster([i1, i2], keeper: i1),
        ]))
        return result
    }

    // MARK: Helpers

    private func makePlan(
        decisions: DedupeDecisions,
        clusters: [DuplicateCluster],
        protected: [String]? = nil,
        sidecarOwners: [String: Set<String>] = [:],
        fanoutProtectedPaths: Set<String> = []
    ) -> DeduplicationPlan {
        DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: clusters,
            configuration: configuration(protected: protected ?? [protectedRoot]),
            snapshot: testScanSnapshot(for: clusters, sidecarOwners: sidecarOwners),
            fanoutProtectedPaths: fanoutProtectedPaths
        )
    }

    /// Everything a plan says except the random unit ids, which are compared as "is in a unit".
    private func signature(_ plan: DeduplicationPlan) -> [String] {
        plan.items.map { item in
            [
                item.path, String(item.sizeBytes), item.owningClusterID.uuidString,
                item.owningClusterKind.rawValue, item.pairOrigin?.rawValue ?? "-",
                item.mediaKind.rawValue, item.expectedIdentity.digest,
                item.mutationUnitID == nil ? "no-unit" : "unit",
                item.sidecarOwnerPaths.sorted().joined(separator: ","),
            ].joined(separator: "|")
        } + ["edited=\(plan.editedVariantsKeptCount)", "protectedKept=\(plan.protectedKeptCount)"]
    }

    private func itemsSignature(_ plan: DeduplicationPlan) -> [String] {
        Array(signature(plan).dropLast())
    }

    private func item(_ path: String, unit: UUID? = nil, owners: Set<String> = []) -> DeduplicationPlan.Item {
        DeduplicationPlan.Item(
            path: path,
            sizeBytes: 10,
            owningClusterID: UUID(),
            owningClusterKind: .exactDuplicate,
            pairOrigin: owners.isEmpty ? nil : .sidecar,
            expectedIdentity: FileIdentity(size: 10, digest: path),
            mutationUnitID: unit,
            sidecarOwnerPaths: owners
        )
    }

    private func candidate(
        _ path: String,
        isRaw: Bool = false,
        pairedPath: String? = nil,
        isLivePhotoStill: Bool = false,
        sidecarPaths: [String] = [],
        mediaKind: MediaKind = .photo
    ) -> PhotoCandidate {
        PhotoCandidate(
            path: path,
            size: 1_000,
            modificationTime: 0,
            isRaw: isRaw,
            isLivePhotoStill: isLivePhotoStill,
            pairedPath: pairedPath,
            mediaKind: mediaKind,
            sidecarPaths: sidecarPaths
        )
    }

    private func cluster(
        _ members: [PhotoCandidate],
        kind: ClusterKind = .exactDuplicate,
        confidence: ConfidenceLevel = .high,
        keeper: PhotoCandidate? = nil
    ) -> DuplicateCluster {
        DuplicateCluster(
            id: UUID(),
            kind: kind,
            members: members,
            suggestedKeeperIDs: [(keeper ?? members[0]).id],
            bytesIfPruned: 0,
            annotation: ClusterAnnotation(confidence: confidence, matchReason: MatchReason(kind: kind), warnings: [])
        )
    }

    private func configuration(protected: [String]) -> DeduplicateConfiguration {
        DeduplicateConfiguration(
            destinationPath: "/tmp/destination",
            timeWindowSeconds: 30,
            similarityThreshold: 0.9,
            dhashHammingThreshold: 5,
            treatRawJpegPairsAsUnit: true,
            treatLivePhotoPairsAsUnit: true,
            protectedFolders: protected
        )
    }
}
