import Foundation

/// Single source of truth for "what files will the executor mutate, given
/// these decisions and clusters?". Used by both the commit footer (preview
/// counts) and the executor (so the audit receipt is exhaustive).
///
/// Resolution order:
///
/// 0. Protected folders (INV-35). A cluster member inside a protected folder,
///    or in a unit (pair or sidecar) with a protected file, is forced to Keep,
///    and a high-confidence exact group with a protected copy removes only the
///    unprotected copies. No later step may add a protected path to the plan,
///    and a final sweep removes any protected path and its whole unit.
/// 1. Compute each cluster member's effective decision (explicit user
///    decision, or fall back to the cluster's suggested keepers).
/// 2. Pair-as-unit conflict resolution (Keep wins). For each paired pair
///    whose `kind` toggle is enabled, if either side has effective Keep
///    the other side is forced to Keep too. This stops the previous bug
///    where an explicit Keep on one half got silently overridden by a
///    Delete on the other half.
/// 3. Per-cluster safety rail: skip any cluster whose effective decisions
///    are all Delete after step 2 (never empty a cluster). Its members are
///    then protected from steps 4 and 5 as well (INV-32).
/// 4. Emit Items for direct cluster-member Deletes, with cluster ownership.
/// 5. Pair expansion for partners outside any cluster (Live Photo MOV
///    halves, mainly). Each toggle is honored independently — disabling
///    RAW pairing no longer accidentally leaves Live Photo pairing's
///    expansion untouched, and vice versa. Partner inherits its
///    triggering member's cluster ownership so the receipt is complete.
///    A partner listed in `fanoutProtectedPaths` (members of groups the
///    caller did not pass because they are not reviewed) is never added.
///    A partner is trashed only when it is itself a duplicate (INV-14): a
///    partner outside every cluster stays, except a Live Photo MOV, which is
///    never clustered and so is added only when a member the plan keeps owns
///    a MOV of its own. The scanner also ranks the copy that has a partner
///    as the suggested keeper, so the lone copy is the one removed.
public enum DeduplicationPlanner {
    public static func plan(
        decisions: DedupeDecisions,
        clusters: [DuplicateCluster],
        configuration: DeduplicateConfiguration,
        snapshot: DeduplicateScanSnapshot,
        fanoutProtectedPaths: Set<String> = []
    ) -> DeduplicationPlan {
        let protection = configuration.protection
        // 0. Forced Keep set (INV-35) and the protected-keeper deletes.
        let forcedKeep = forcedKeepPaths(
            in: clusters,
            protection: protection,
            configuration: configuration,
            sidecarOwners: snapshot.sidecarOwners
        )
        let keeperDeletes = protectedKeeperDeletes(in: clusters, configuration: configuration)
        var protectedKept: Set<String> = []

        // 1. Effective decision per cluster member.
        struct Effective {
            var decision: DedupeDecision
            var source: DecisionSource
            let cluster: DuplicateCluster
            let member: PhotoCandidate
        }
        enum DecisionSource: Int {
            case defaultKeep = 0
            case automatic = 1
            case explicit = 2
            case protected = 3
        }
        func mergeEffective(_ existing: Effective, _ candidate: Effective) -> Effective {
            if existing.decision != candidate.decision {
                return existing.decision == .keep ? existing : candidate
            }
            if candidate.source.rawValue > existing.source.rawValue {
                return candidate
            }
            return existing
        }
        var effective: [String: Effective] = [:]
        var mutationUnitByPath: [String: UUID] = [:]
        for cluster in clusters {
            let suggestedKeepers = Set(cluster.suggestedKeeperIDs.prefix(1))
            let canAutoSelectDeletes = isAutomaticCommitEligible(cluster)
            let clusterHasProtectedKeeper = hasProtectedKeeper(cluster, protection: protection)
            for member in cluster.members {
                let explicitDecision = decisions.decision(for: member.path)
                // INV-31: an edited variant is deleted only by an explicit
                // user Delete on that exact path, never by automatic selection.
                let decision = explicitDecision
                    ?? (canAutoSelectDeletes && !member.isProtectedEditedVariant
                        ? (suggestedKeepers.contains(member.id) ? .keep : .delete)
                        : .keep)
                let source: DecisionSource = if explicitDecision != nil {
                    .explicit
                } else if canAutoSelectDeletes && !member.isProtectedEditedVariant {
                    .automatic
                } else {
                    .defaultKeep
                }
                // INV-35: a protected file or unit member is forced to Keep; in an
                // exact group with a protected copy the others are removed.
                let isForcedKeep = forcedKeep.contains(member.path)
                if isForcedKeep && decision == .delete {
                    protectedKept.insert(member.path)
                }
                let finalDecision: DedupeDecision
                let finalSource: DecisionSource
                if isForcedKeep {
                    finalDecision = .keep
                    finalSource = .protected
                } else if clusterHasProtectedKeeper
                    && explicitDecision == nil
                    && !member.isProtectedEditedVariant
                {
                    finalDecision = keeperDeletes.contains(member.path) ? .delete : .keep
                    finalSource = keeperDeletes.contains(member.path) ? .automatic : .defaultKeep
                } else {
                    finalDecision = decision
                    finalSource = source
                }
                let candidateEffective = Effective(
                    decision: finalDecision,
                    source: finalSource,
                    cluster: cluster,
                    member: member
                )
                if let existing = effective[member.path] {
                    effective[member.path] = mergeEffective(existing, candidateEffective)
                } else {
                    effective[member.path] = candidateEffective
                }
                if let partner = member.pairedPath,
                   pairKindEnabled(pairKind(for: member), in: configuration)
                {
                    let unitID = mutationUnitByPath[member.path]
                        ?? mutationUnitByPath[partner]
                        ?? UUID()
                    mutationUnitByPath[member.path] = unitID
                    mutationUnitByPath[partner] = unitID
                }
            }
        }

        // 2. Pair-as-unit conflict resolution: Keep wins regardless of
        // *why* a member ended up Keep. Whether the Keep is explicit,
        // automatic (high-confidence keeper), or implicit (low/medium-
        // confidence cluster with no auto-deletes), pairing it with a
        // Delete partner flips the Delete back to Keep. This restores
        // the AGENTS.md safety invariant in the case where a user marks
        // one half of a pair Delete and the other half is sitting at
        // default-Keep — the UI shows both as Keep, the user expects
        // both to survive, and pair-fanout would otherwise silently
        // delete the unmarked partner. Iterate over a snapshot of the
        // keys because we mutate the map.
        for path in Array(effective.keys) {
            guard let info = effective[path], let partner = info.member.pairedPath else { continue }
            let kind = pairKind(for: info.member)
            if !pairKindEnabled(kind, in: configuration) { continue }
            guard let partnerInfo = effective[partner] else { continue }
            switch (info.decision, partnerInfo.decision) {
            case (.keep, .delete):
                effective[partner]?.decision = .keep
            case (.delete, .keep):
                effective[path]?.decision = .keep
            default:
                break
            }
        }

        // 3. Per-cluster safety rail.
        var skipped: Set<UUID> = []
        for cluster in clusters {
            let allDelete = cluster.members.allSatisfy {
                effective[$0.path]?.decision == .delete
            }
            if allDelete { skipped.insert(cluster.id) }
        }
        // INV-32: the members of a skipped cluster stay, whichever route
        // would remove them. Without this a cluster the rail skipped could
        // still be emptied by pair fanout from another cluster (step 5) or
        // by an overlapping cluster that lists the same files (step 4).
        var railProtectedPaths: Set<String> = []
        for cluster in clusters where skipped.contains(cluster.id) {
            railProtectedPaths.formUnion(cluster.members.map(\.path))
        }

        // 4. Direct deletes (cluster members marked Delete).
        var planItems: [String: DeduplicationPlan.Item] = [:]
        for cluster in clusters where !skipped.contains(cluster.id) {
            for member in cluster.members {
                guard effective[member.path]?.decision == .delete else { continue }
                if planItems[member.path] != nil { continue }
                if railProtectedPaths.contains(member.path) { continue }
                guard !protection.contains(member.path) else { continue }
                guard let expectedIdentity = snapshot.identitiesByPath[member.path] else {
                    continue
                }
                planItems[member.path] = DeduplicationPlan.Item(
                    path: member.path,
                    sizeBytes: expectedIdentity.size,
                    owningClusterID: cluster.id,
                    owningClusterKind: cluster.kind,
                    pairOrigin: nil,
                    mediaKind: member.mediaKind,
                    expectedIdentity: expectedIdentity,
                    mutationUnitID: mutationUnitByPath[member.path]
                )
            }
        }

        // 5. Pair expansion for partners that may not be cluster members.
        // Reverse map of partner path → all referencing owners (including
        // singleton stills from the scan snapshot and members across all
        // clusters). A shared partner (e.g. N-to-1 Live Photo stills sharing
        // one `.MOV`) must survive whenever any referencing owner survives
        // (INV-14).
        var partnerOwners: [String: Set<String>] = configuration.treatLivePhotoPairsAsUnit
            ? snapshot.livePhotoPartnerOwners
            : [:]
        for cluster in clusters {
            for member in cluster.members {
                guard let partner = member.pairedPath,
                      pairKindEnabled(pairKind(for: member), in: configuration)
                else { continue }
                partnerOwners[partner, default: []].insert(member.path)
            }
        }
        for cluster in clusters where !skipped.contains(cluster.id) {
            for member in cluster.members {
                guard let owningItem = planItems[member.path], owningItem.pairOrigin == nil else { continue }
                guard let partner = member.pairedPath else { continue }
                let kind = pairKind(for: member)
                if !pairKindEnabled(kind, in: configuration) { continue }
                if protection.contains(partner) {
                    protectedKept.insert(partner)
                    continue
                }
                // INV-14: if any referencing owner survives (in this cluster,
                // another cluster, or as a singleton outside every cluster),
                // the shared partner must survive.
                if let owners = partnerOwners[partner],
                   !owners.allSatisfy({ planItems[$0] != nil })
                {
                    continue
                }
                // If the partner is a cluster member with effective Keep,
                // step 2 already neutralised this conflict. Defensive
                // belt-and-braces check that also closes the order-of-
                // operations gap where step 3's safety rail ran before
                // step 5's pair fanout and so couldn't catch the
                // cluster-empty case.
                if effective[partner]?.decision == .keep {
                    continue
                }
                if railProtectedPaths.contains(partner) { continue }
                // A partner that belongs to a group nobody has reviewed stays;
                // its own group decides its fate once it is reviewed.
                if fanoutProtectedPaths.contains(partner) { continue }
                // INV-31: pair fanout never adds an edited variant. A partner
                // outside every cluster carries no scanner flag, so the file
                // name convention is the fail-closed fallback.
                if effective[partner]?.member.isProtectedEditedVariant
                    ?? (DeduplicatePairDetector.editedVariantOriginalKey(forVariantPath: partner) != nil)
                {
                    continue
                }
                // Explicit per-pair Keep override. Lets the user preserve a
                // singleton partner (typically the Live Photo MOV half) that
                // isn't a cluster member and therefore has no slot in the
                // `effective` decision map for step 2 to act on.
                if decisions.pairKeepOverrides.contains(partner) {
                    continue
                }
                // INV-14: a partner is trashed only when it is itself a
                // duplicate. A partner that is no cluster member is never a
                // duplicate by exact content: RAW files are identity-hashed
                // and exact-clustered, so a RAW outside every cluster has no
                // identical copy and stays. Live Photo MOVs are never
                // clustered, so a MOV outside every cluster goes only when a
                // member this plan keeps owns a MOV of its own.
                if effective[partner] == nil {
                    guard kind == .livePhoto, clusterKeepsAMemberWithItsOwnPartner(
                        of: kind, excluding: partner, in: cluster, planItems: planItems, configuration: configuration
                    ) else { continue }
                }
                if planItems[partner] != nil { continue }
                guard let expectedIdentity = snapshot.identitiesByPath[partner] else {
                    continue
                }
                let partnerMediaKind = effective[partner]?.member.mediaKind
                    ?? (MediaLibraryRules.isVideoFile(path: partner) ? .video : .photo)
                planItems[partner] = DeduplicationPlan.Item(
                    path: partner,
                    sizeBytes: expectedIdentity.size,
                    owningClusterID: owningItem.owningClusterID,
                    owningClusterKind: owningItem.owningClusterKind,
                    pairOrigin: kind == .livePhoto ? .livePhoto : .rawJpeg,
                    mediaKind: partnerMediaKind,
                    expectedIdentity: expectedIdentity,
                    mutationUnitID: mutationUnitByPath[partner] ?? mutationUnitByPath[member.path]
                )
            }
        }

        // 6. Sidecar fanout. A metadata sidecar (e.g. `.xmp`) travels with its
        // parent photo as a unit. It is deleted only when EVERY photo that
        // references it is also being deleted — Keep-wins, mirroring step 2 for
        // pairs. Because a sidecar can be shared across a basename unit
        // (`photo.xmp` applies to both `photo.raw` and `photo.jpg`), and a pair
        // partner that shares the basename may be surviving outside this
        // cluster, the guard is conservative: any surviving owner — or any
        // owner whose pair partner survives — keeps the sidecar. Over-keeping a
        // sidecar is safe; deleting one whose parent survives is data loss.
        // Seed with the complete reverse map the scanner observed across
        // EVERY image (Finding #2). Without it, an owner that isn't a
        // duplicate-cluster member — e.g. a surviving singleton `A.heic`
        // sharing `A.xmp` with a clustered `A.jpg` — is invisible to the
        // deletion gate, so the sidecar would be trashed while a referencing
        // photo survives. Merging the cluster-derived owners below keeps the
        // map correct even when an older caller passes nothing.
        var ownersByCanonicalSidecar: [String: Set<String>] = [:]
        var sidecarPathsByCanonicalKey: [String: Set<String>] = [:]
        for (sidecar, owners) in snapshot.sidecarOwners {
            let key = DeduplicatePairDetector.canonicalSidecarKey(for: sidecar)
            ownersByCanonicalSidecar[key, default: []].formUnion(owners)
            sidecarPathsByCanonicalKey[key, default: []].insert(sidecar)
        }
        var memberByPath: [String: PhotoCandidate] = [:]
        for cluster in clusters {
            for member in cluster.members {
                memberByPath[member.path] = member
                for sidecar in member.sidecarPaths {
                    let key = DeduplicatePairDetector.canonicalSidecarKey(for: sidecar)
                    ownersByCanonicalSidecar[key, default: []].insert(member.path)
                    sidecarPathsByCanonicalKey[key, default: []].insert(sidecar)
                }
            }
        }
        for (key, owners) in ownersByCanonicalSidecar {
            let everyOwnerDeleted = owners.allSatisfy { planItems[$0] != nil }
            guard everyOwnerDeleted else { continue }
            let anyOwnerHasSurvivingPartner = owners.contains { ownerPath in
                guard let partner = memberByPath[ownerPath]?.pairedPath else { return false }
                return planItems[partner] == nil
            }
            guard !anyOwnerHasSurvivingPartner else { continue }
            guard let anchorPath = owners.sorted().first,
                  let anchorItem = planItems[anchorPath] else { continue }
            // Spellings that differ only in case are one file on case-insensitive APFS. The plan
            // names a file once: a spelling whose contents match one already planned is the same
            // file there, and on a case-sensitive volume leaving it is the safe side.
            var plannedIdentities: Set<FileIdentity> = []
            for sidecar in (sidecarPathsByCanonicalKey[key] ?? []).sorted() {
                guard !protection.contains(sidecar) else { continue }
                guard planItems[sidecar] == nil else { continue }
                guard let sidecarIdentity = snapshot.identitiesByPath[sidecar] else {
                    continue
                }
                guard plannedIdentities.insert(sidecarIdentity).inserted else { continue }
                planItems[sidecar] = DeduplicationPlan.Item(
                    path: sidecar,
                    sizeBytes: sidecarIdentity.size,
                    owningClusterID: anchorItem.owningClusterID,
                    owningClusterKind: anchorItem.owningClusterKind,
                    pairOrigin: .sidecar,
                    mediaKind: .photo,
                    expectedIdentity: sidecarIdentity,
                    sidecarOwnerPaths: owners
                )
            }
        }

        // INV-35 tripwire: nothing protected, and no unit with a protected
        // member, may reach the executor, whatever route added it.
        planItems = removingProtectedUnits(planItems, protection)

        // INV-31 footer count: protected variants that stay while an original
        // beside them (same folder, same stem) is being deleted.
        let deletedOriginalKeys = Set(planItems.values.compactMap { item in
            item.pairOrigin == .sidecar
                ? nil
                : DeduplicatePairDetector.editedVariantOriginalKey(forOriginalPath: item.path)
        })
        var keptVariantPaths: Set<String> = []
        for cluster in clusters {
            for member in cluster.members where member.isProtectedEditedVariant && planItems[member.path] == nil {
                if let key = DeduplicatePairDetector.editedVariantOriginalKey(forVariantPath: member.path),
                   deletedOriginalKeys.contains(key)
                {
                    keptVariantPaths.insert(member.path)
                }
            }
        }

        return DeduplicationPlan(
            items: planItems.values.sorted { $0.path < $1.path },
            editedVariantsKeptCount: keptVariantPaths.count,
            protectedKeptCount: protectedKept.count,
            exactGroups: exactGroups(in: clusters, snapshot: snapshot, targets: planItems)
        )
    }

    private static func exactGroups(
        in clusters: [DuplicateCluster],
        snapshot: DeduplicateScanSnapshot,
        targets: [String: DeduplicationPlan.Item]
    ) -> [DeduplicationPlan.ExactGroup] {
        guard !targets.isEmpty else { return [] }
        var groupPaths = snapshot.exactGroupPaths
        for cluster in clusters where cluster.kind == .exactDuplicate && groupPaths[cluster.id] == nil {
            groupPaths[cluster.id] = cluster.members.map(\.path)
        }

        // An overlapping group's member may be deleted under another group's
        // ownership. Use final paths, including pair fanout, and require scan
        // evidence of the same bytes at a path the whole plan will leave.
        return groupPaths.keys.sorted { $0.uuidString < $1.uuidString }.flatMap { id in
            let paths = groupPaths[id, default: []]
            let selected = paths.compactMap { targets[$0] }
            guard !selected.isEmpty else { return [DeduplicationPlan.ExactGroup]() }
            let selectedByIdentity = Dictionary(grouping: selected, by: \.expectedIdentity)
            var survivorsByIdentity: [FileIdentity: [String]] = [:]
            for path in paths where targets[path] == nil {
                guard let identity = snapshot.identitiesByPath[path] else { continue }
                survivorsByIdentity[identity, default: []].append(path)
            }
            return selectedByIdentity.map { identity, items in
                return DeduplicationPlan.ExactGroup(
                    identity: identity,
                    targetPaths: items.map(\.path).sorted(),
                    survivorPaths: survivorsByIdentity[identity, default: []].sorted()
                )
            }.sorted { $0.targetPaths[0] < $1.targetPaths[0] }
        }
    }

    public static func suggestedDecisions(
        for clusters: [DuplicateCluster],
        configuration: DeduplicateConfiguration,
        hardDelete: Bool = false
    ) -> DedupeDecisions {
        var byPath: [String: DedupeDecision] = [:]
        let protection = configuration.protection
        let forcedKeep = forcedKeepPaths(
            in: clusters,
            protection: protection,
            configuration: configuration,
            sidecarOwners: [:]
        )
        let keeperDeletes = protectedKeeperDeletes(in: clusters, configuration: configuration)
        for cluster in clusters {
            let keepers = Set(cluster.suggestedKeeperIDs.prefix(1))
            let clusterHasProtectedKeeper = hasProtectedKeeper(cluster, protection: protection)
            for member in cluster.members {
                // INV-35: the preview applies the same forced Keep and protected-keeper rule as `plan`.
                if forcedKeep.contains(member.path) {
                    byPath[member.path] = .keep
                    continue
                }
                if clusterHasProtectedKeeper && !member.isProtectedEditedVariant {
                    byPath[member.path] = keeperDeletes.contains(member.path) ? .delete : .keep
                    continue
                }
                // INV-31: a suggestion never marks an edited variant Delete.
                // Keep-wins across overlapping clusters so a later cluster never
                // overwrites another cluster's suggested keeper to Delete (CF-18).
                let candidateDecision: DedupeDecision = (keepers.contains(member.id) || member.isProtectedEditedVariant) ? .keep : .delete
                if byPath[member.path] != .keep {
                    byPath[member.path] = candidateDecision
                }
            }
        }
        applyPairKeepWins(to: &byPath, clusters: clusters, configuration: configuration)
        return DedupeDecisions(byPath: byPath, hardDelete: false)
    }

    /// The choices a review opens with: the suggestion for groups that may be selected
    /// automatically, and Keep for every member of a review-only group (INV-06). A file in
    /// both kinds of group starts on Keep, so changing one photo in the review-only group
    /// never selects another.
    public static func startingDecisions(
        for clusters: [DuplicateCluster],
        configuration: DeduplicateConfiguration
    ) -> DedupeDecisions {
        var byPath = suggestedDecisions(for: clusters, configuration: configuration).byPath
        for path in reviewOnlyPaths(in: clusters) {
            byPath[path] = .keep
        }
        applyPairKeepWins(to: &byPath, clusters: clusters, configuration: configuration)
        return DedupeDecisions(byPath: byPath, hardDelete: false)
    }

    /// Members of the groups that are never selected automatically.
    public static func reviewOnlyPaths(in clusters: [DuplicateCluster]) -> Set<String> {
        Set(clusters.lazy.filter { !isAutomaticCommitEligible($0) }.flatMap { $0.members.lazy.map(\.path) })
    }

    public static func automaticDecisions(
        for clusters: [DuplicateCluster],
        configuration: DeduplicateConfiguration
    ) -> DedupeDecisions {
        suggestedDecisions(
            for: clusters.filter(isAutomaticCommitEligible),
            configuration: configuration,
            hardDelete: false
        )
    }

    // MARK: - Helpers

    private static func clusterKeepsAMemberWithItsOwnPartner(
        of kind: DeduplicatePairDetector.Pair.Kind,
        excluding partner: String,
        in cluster: DuplicateCluster,
        planItems: [String: DeduplicationPlan.Item],
        configuration: DeduplicateConfiguration
    ) -> Bool {
        cluster.members.contains { member in
            planItems[member.path] == nil
                && member.pairedPath != nil
                && member.pairedPath != partner
                && pairKind(for: member) == kind
                && pairKindEnabled(kind, in: configuration)
        }
    }

    public static func isAutomaticCommitEligible(_ cluster: DuplicateCluster) -> Bool {
        // AGENTS-INVARIANT: 6 — Structural guard: a non-exact video cluster is
        // never eligible for automatic deletion, even if a future annotation
        // bug marks it high confidence. Perceptual video matching is always
        // review-only in the first release; this is the second of the two
        // guards (the other clamps confidence in ClusterConfidenceScorer) so
        // the safety property holds regardless of how confidence is computed.
        if cluster.kind != .exactDuplicate,
           cluster.members.contains(where: { $0.mediaKind == .video }) {
            return false
        }
        let confidence = cluster.annotation?.confidence ?? .medium
        return confidence == .high
    }

    static func applyPairKeepWins(
        to decisions: inout [String: DedupeDecision],
        clusters: [DuplicateCluster],
        configuration: DeduplicateConfiguration
    ) {
        for cluster in clusters {
            for member in cluster.members {
                guard let partner = member.pairedPath else { continue }
                guard decisions[member.path] != nil, decisions[partner] != nil else { continue }
                let kind = pairKind(for: member)
                if !pairKindEnabled(kind, in: configuration) { continue }
                if decisions[member.path] == .keep || decisions[partner] == .keep {
                    decisions[member.path] = .keep
                    decisions[partner] = .keep
                }
            }
        }
    }

    static func pairKind(for member: PhotoCandidate) -> DeduplicatePairDetector.Pair.Kind {
        if member.isLivePhotoStill { return .livePhoto }
        if let partner = member.pairedPath {
            let ext = MediaLibraryRules.normalizedExtension(for: partner)
            if ext == ".mov" || ext == ".m4v" { return .livePhoto }
        }
        return .rawJpeg
    }

    /// The members `plan` forces to Keep because of protected folders: a protected file, a member
    /// whose enabled-kind partner is protected, or one that owns (or shares an owner with) a
    /// protected sidecar. The review reads this set instead of re-deriving it, so what it shows as
    /// kept is what the plan keeps.
    public static func protectedKeepPaths(
        in clusters: [DuplicateCluster],
        configuration: DeduplicateConfiguration,
        snapshot: DeduplicateScanSnapshot
    ) -> Set<String> {
        forcedKeepPaths(
            in: clusters,
            protection: configuration.protection,
            configuration: configuration,
            sidecarOwners: snapshot.sidecarOwners
        )
    }

    /// Step 0 (INV-35): every cluster member that must stay. It is a protected file,
    /// a member whose enabled-kind partner is protected, or a member that owns (or
    /// shares an owner with) a protected sidecar.
    private static func forcedKeepPaths(
        in clusters: [DuplicateCluster],
        protection: DeduplicationProtection,
        configuration: DeduplicateConfiguration,
        sidecarOwners: [String: Set<String>]
    ) -> Set<String> {
        guard !protection.isEmpty else { return [] }
        var protectedSidecarOwners: Set<String> = []
        for (sidecar, owners) in sidecarOwners where protection.contains(sidecar) {
            protectedSidecarOwners.formUnion(owners)
        }
        var forced: Set<String> = []
        for cluster in clusters {
            for member in cluster.members {
                let partnerIsProtected: Bool
                if let partner = member.pairedPath,
                   pairKindEnabled(pairKind(for: member), in: configuration)
                {
                    partnerIsProtected = protection.contains(partner)
                } else {
                    partnerIsProtected = false
                }
                if protection.contains(member.path)
                    || partnerIsProtected
                    || member.sidecarPaths.contains(where: { protection.contains($0) })
                    || protectedSidecarOwners.contains(member.path)
                {
                    forced.insert(member.path)
                }
            }
        }
        return forced
    }

    /// An exact group, eligible for automatic selection, with at least one protected copy.
    private static func hasProtectedKeeper(
        _ cluster: DuplicateCluster,
        protection: DeduplicationProtection
    ) -> Bool {
        !protection.isEmpty
            && cluster.kind == .exactDuplicate
            && isAutomaticCommitEligible(cluster)
            && cluster.members.contains { protection.contains($0.path) }
    }

    /// The protected-keeper rule (INV-35, owner answer D-PRF-03): in such a group the
    /// protected copies are the keepers and every unprotected copy is an automatic
    /// Delete, except an edited variant (INV-31) and, when no protected copy has a
    /// RAW or Live Photo partner of its own, a copy that owns one (INV-14).
    /// Callers apply it only to members without an explicit decision and not forced to Keep.
    private static func protectedKeeperDeletes(
        in clusters: [DuplicateCluster],
        configuration: DeduplicateConfiguration
    ) -> Set<String> {
        let protection = configuration.protection
        var deletes: Set<String> = []
        for cluster in clusters where hasProtectedKeeper(cluster, protection: protection) {
            func ownsEnabledPartner(_ member: PhotoCandidate) -> Bool {
                member.pairedPath != nil && pairKindEnabled(pairKind(for: member), in: configuration)
            }
            let protectedCopyHasPartner = cluster.members.contains {
                protection.contains($0.path) && ownsEnabledPartner($0)
            }
            for member in cluster.members {
                guard !protection.contains(member.path), !member.isProtectedEditedVariant else { continue }
                if !protectedCopyHasPartner && ownsEnabledPartner(member) { continue }
                deletes.insert(member.path)
            }
        }
        return deletes
    }

    /// Final sweep (INV-35): drops every protected item, then every item that shares a
    /// removed item's mutation unit and every sidecar owned by a removed path, until
    /// nothing changes. It removes nothing today; it is the tripwire behind steps 0 to 6.
    static func removingProtectedUnits(
        _ items: [String: DeduplicationPlan.Item],
        _ protection: DeduplicationProtection
    ) -> [String: DeduplicationPlan.Item] {
        guard !protection.isEmpty else { return items }
        var remaining = items
        var removing = Set(remaining.keys.filter { protection.contains($0) })
        while !removing.isEmpty {
            var removedUnits: Set<UUID> = []
            for path in removing {
                if let unit = remaining[path]?.mutationUnitID { removedUnits.insert(unit) }
                remaining[path] = nil
            }
            var next: Set<String> = []
            for item in remaining.values {
                if let unit = item.mutationUnitID, removedUnits.contains(unit) {
                    next.insert(item.path)
                } else if !item.sidecarOwnerPaths.isDisjoint(with: removing) {
                    next.insert(item.path)
                }
            }
            removing = next
        }
        return remaining
    }

    static func pairKindEnabled(
        _ kind: DeduplicatePairDetector.Pair.Kind,
        in configuration: DeduplicateConfiguration
    ) -> Bool {
        switch kind {
        case .rawJpeg: return configuration.treatRawJpegPairsAsUnit
        case .livePhoto: return configuration.treatLivePhotoPairsAsUnit
        case .editedVariant: return false
        }
    }

}
