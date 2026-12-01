import Foundation

/// Single source of truth for "what files will the executor mutate, given
/// these decisions and clusters?". Used by both the commit footer (preview
/// counts) and the executor (so the audit receipt is exhaustive).
///
/// Resolution order:
///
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
        // 1. Effective decision per cluster member.
        struct Effective {
            var decision: DedupeDecision
            var source: DecisionSource
            let cluster: DuplicateCluster
            let member: PhotoCandidate
        }
        enum DecisionSource {
            case explicit
            case automatic
            case defaultKeep
        }
        var effective: [String: Effective] = [:]
        var mutationUnitByPath: [String: UUID] = [:]
        for cluster in clusters {
            let suggestedKeepers = Set(cluster.suggestedKeeperIDs.prefix(1))
            let canAutoSelectDeletes = isAutomaticCommitEligible(cluster)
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
                effective[member.path] = Effective(
                    decision: decision,
                    source: source,
                    cluster: cluster,
                    member: member
                )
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
                if railProtectedPaths.contains(member.path) { continue }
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
        for cluster in clusters where !skipped.contains(cluster.id) {
            for member in cluster.members {
                guard let owningItem = planItems[member.path], owningItem.pairOrigin == nil else { continue }
                guard let partner = member.pairedPath else { continue }
                let kind = pairKind(for: member)
                if !pairKindEnabled(kind, in: configuration) { continue }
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
                        of: kind, in: cluster, planItems: planItems, configuration: configuration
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
        var ownersBySidecar: [String: Set<String>] = snapshot.sidecarOwners
        var memberByPath: [String: PhotoCandidate] = [:]
        for cluster in clusters {
            for member in cluster.members {
                memberByPath[member.path] = member
                for sidecar in member.sidecarPaths {
                    ownersBySidecar[sidecar, default: []].insert(member.path)
                }
            }
        }
        for (sidecar, owners) in ownersBySidecar {
            guard planItems[sidecar] == nil else { continue }
            let everyOwnerDeleted = owners.allSatisfy { planItems[$0] != nil }
            guard everyOwnerDeleted else { continue }
            let anyOwnerHasSurvivingPartner = owners.contains { ownerPath in
                guard let partner = memberByPath[ownerPath]?.pairedPath else { return false }
                return planItems[partner] == nil
            }
            guard !anyOwnerHasSurvivingPartner else { continue }
            guard let anchorPath = owners.sorted().first,
                  let anchorItem = planItems[anchorPath] else { continue }
            guard let sidecarIdentity = snapshot.identitiesByPath[sidecar] else {
                continue
            }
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
            editedVariantsKeptCount: keptVariantPaths.count
        )
    }

    public static func suggestedDecisions(
        for clusters: [DuplicateCluster],
        configuration: DeduplicateConfiguration,
        hardDelete: Bool = false
    ) -> DedupeDecisions {
        var byPath: [String: DedupeDecision] = [:]
        for cluster in clusters {
            let keepers = Set(cluster.suggestedKeeperIDs.prefix(1))
            for member in cluster.members {
                // INV-31: a suggestion never marks an edited variant Delete.
                byPath[member.path] = keepers.contains(member.id) || member.isProtectedEditedVariant ? .keep : .delete
            }
        }
        applyPairKeepWins(to: &byPath, clusters: clusters, configuration: configuration)
        return DedupeDecisions(byPath: byPath, hardDelete: false)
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
        in cluster: DuplicateCluster,
        planItems: [String: DeduplicationPlan.Item],
        configuration: DeduplicateConfiguration
    ) -> Bool {
        cluster.members.contains { member in
            planItems[member.path] == nil
                && member.pairedPath != nil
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
