import Foundation

public struct DeduplicateReviewRestoration: Equatable, Sendable {
    public let decisions: DedupeDecisions           // suggested decisions overlaid with restored ones
    public let approvedClusterIDs: Set<UUID>
    public let focusClusterID: UUID?
    public let restoredDecisionCount: Int
    public let droppedDecisionCount: Int            // path missing from scan, or identity differs
    public let unduplicatedDecisionCount: Int       // of the dropped: in no group, and not seen to have changed
    public let restoredGroupCount: Int
    public let changedGroupCount: Int               // unapproved cluster that still holds a reviewed file
    public let settingsChanged: Bool                // fingerprint differs
    public let savedAt: Date
}

public enum DeduplicateReviewRestorer {
    /// Rules:
    /// 1. Start from `suggested` (the store's startingDecisions(for:)).
    /// 2. For each saved decision: if `snapshot.identitiesByPath[path] == identity` and the path is a member of some cluster → set byPath[path] = decision, restored += 1; else dropped += 1.
    /// 3. For each cluster: key = groupKey(for:snapshot:); if key != nil and approvals contains key with the same memberCount → approvedClusterIDs.insert(cluster.id), restoredGroup += 1.
    ///    changedGroupCount = the unapproved clusters that hold a file from a reviewed group (by path
    ///    or content), never more than approvals.count − restoredGroupCount. A group that is gone
    ///    cannot be looked at again, so it is not counted.
    /// 4. A cluster is approved only if every member that had a saved decision was restored; if any member's decision was dropped, the cluster is NOT approved (it needs another look) even if its key matched. (Keys are identity-based so this can only happen with duplicate paths; implement it anyway.)
    ///    Also (D-DDP-101): every member path of the cluster must have a restored saved decision, so a renamed or moved member cannot ride on a matching key.
    /// 5. focusClusterID = the cluster whose key == focusGroupKey, else nil.
    /// 6. `hardDelete` stays false; `pairKeepOverrides` stays as in `suggested`.
    public static func restore(
        snapshot saved: DeduplicateReviewSnapshot,
        clusters: [DuplicateCluster],
        scanSnapshot: DeduplicateScanSnapshot,
        suggested: DedupeDecisions,
        currentFingerprint: String
    ) -> DeduplicateReviewRestoration {
        let memberPaths = Set(clusters.flatMap { $0.members.map(\.path) })
        let reviewOnlyPaths = DeduplicationPlanner.reviewOnlyPaths(in: clusters)

        var byPath = suggested.byPath
        var restoredDecisionCount = 0
        var droppedDecisionCount = 0
        var unduplicatedDecisionCount = 0
        var droppedPaths: Set<String> = []
        var restoredPaths: Set<String> = []
        var unreviewedMatches: [String: DedupeDecision] = [:]
        for savedDecision in saved.decisions {
            if scanSnapshot.identitiesByPath[savedDecision.path] == savedDecision.identity,
               memberPaths.contains(savedDecision.path) {
                if savedDecision.inReviewedGroup {
                    byPath[savedDecision.path] = savedDecision.decision
                    restoredPaths.insert(savedDecision.path)
                    restoredDecisionCount += 1
                } else {
                    // INV-06: nobody chose this Delete, so it never comes back in a review-only
                    // group, where changing one photo would otherwise select it.
                    unreviewedMatches[savedDecision.path] = reviewOnlyPaths.contains(savedDecision.path)
                        ? .keep : savedDecision.decision
                }
            } else {
                if savedDecision.inReviewedGroup {
                    droppedDecisionCount += 1
                    // Only the wording depends on this: either way the choice is cleared. A file the
                    // scan did not read (gone, or a video no other file matches in size) cannot be
                    // shown to have changed, only to be in no group.
                    let current = scanSnapshot.ungroupedIdentitiesByPath[savedDecision.path]
                        ?? scanSnapshot.identitiesByPath[savedDecision.path]
                    if !memberPaths.contains(savedDecision.path),
                       current == nil || current == savedDecision.identity {
                        unduplicatedDecisionCount += 1
                    }
                }
                droppedPaths.insert(savedDecision.path)
            }
        }

        // D-DDP-124: a decision from a never-approved group carries no cluster, so restore it
        // only when every member of its cluster has a matching saved decision and the result
        // still keeps a file. Otherwise the cluster keeps its fresh suggestion.
        for cluster in clusters {
            let paths = cluster.members.map(\.path)
            guard paths.contains(where: { unreviewedMatches[$0] != nil }),
                  paths.allSatisfy({ restoredPaths.contains($0) || unreviewedMatches[$0] != nil })
            else { continue }
            // Look the keeper up per path: copying the whole map for each cluster made a
            // large restore quadratic.
            guard paths.contains(where: { (unreviewedMatches[$0] ?? byPath[$0]) == .keep }) else { continue }
            for path in paths { if let decision = unreviewedMatches[path] { byPath[path] = decision } }
        }

        var approvalCountsByKey: [String: Set<Int>] = [:]
        for approval in saved.approvals {
            approvalCountsByKey[approval.groupKey, default: []].insert(approval.memberCount)
        }

        var approvedClusterIDs: Set<UUID> = []
        var focusClusterID: UUID?
        for cluster in clusters {
            guard let key = DeduplicateReviewKeys.groupKey(for: cluster, snapshot: scanSnapshot) else { continue }
            if let focusKey = saved.focusGroupKey, focusClusterID == nil, key == focusKey {
                focusClusterID = cluster.id
            }
            guard approvalCountsByKey[key]?.contains(cluster.members.count) == true else { continue }
            guard !cluster.members.contains(where: { droppedPaths.contains($0.path) }) else { continue }
            // Identity is content-only, so a matching key says nothing about paths: every
            // member must also carry a restored saved decision for its own path.
            guard cluster.members.allSatisfy({ restoredPaths.contains($0.path) }) else { continue }
            approvedClusterIDs.insert(cluster.id)
        }

        let reviewed = saved.decisions.filter(\.inReviewedGroup)
        let reviewedPaths = Set(reviewed.map(\.path))
        let reviewedIdentities = Set(reviewed.map(\.identity))
        let groupsStillThere = clusters.filter { cluster in
            !approvedClusterIDs.contains(cluster.id) && cluster.members.contains { member in
                reviewedPaths.contains(member.path)
                    || scanSnapshot.identitiesByPath[member.path].map(reviewedIdentities.contains) == true
            }
        }.count

        return DeduplicateReviewRestoration(
            decisions: DedupeDecisions(byPath: byPath, pairKeepOverrides: suggested.pairKeepOverrides),
            approvedClusterIDs: approvedClusterIDs,
            focusClusterID: focusClusterID,
            restoredDecisionCount: restoredDecisionCount,
            droppedDecisionCount: droppedDecisionCount,
            unduplicatedDecisionCount: unduplicatedDecisionCount,
            restoredGroupCount: approvedClusterIDs.count,
            changedGroupCount: min(max(0, saved.approvals.count - approvedClusterIDs.count), groupsStillThere),
            settingsChanged: saved.configurationFingerprint != currentFingerprint,
            savedAt: saved.savedAt
        )
    }

    /// Inverse: build a snapshot from live state. Decisions without an identity in the scan snapshot are omitted (they could never be restored).
    public static func capture(
        folderPath: String,
        savedAt: Date,
        configuration: DeduplicateConfiguration,
        decisions: DedupeDecisions,
        approvedClusterIDs: Set<UUID>,
        clusters: [DuplicateCluster],
        scanSnapshot: DeduplicateScanSnapshot,
        focusClusterID: UUID?
    ) -> DeduplicateReviewSnapshot {
        let reviewedPaths = Set(
            clusters.filter { approvedClusterIDs.contains($0.id) }.flatMap { $0.members.map(\.path) }
        )
        let savedDecisions: [DeduplicateSavedDecision] = decisions.byPath
            .sorted { $0.key < $1.key }
            .compactMap { path, decision in
                guard let identity = scanSnapshot.identitiesByPath[path] else { return nil }
                return DeduplicateSavedDecision(
                    path: path,
                    identity: identity,
                    decision: decision,
                    inReviewedGroup: reviewedPaths.contains(path)
                )
            }

        var approvals: [DeduplicateSavedGroupApproval] = []
        var focusGroupKey: String?
        for cluster in clusters {
            guard let key = DeduplicateReviewKeys.groupKey(for: cluster, snapshot: scanSnapshot) else { continue }
            if approvedClusterIDs.contains(cluster.id) {
                approvals.append(DeduplicateSavedGroupApproval(groupKey: key, memberCount: cluster.members.count))
            }
            if cluster.id == focusClusterID {
                focusGroupKey = key
            }
        }

        return DeduplicateReviewSnapshot(
            folderPath: URL(fileURLWithPath: folderPath).standardizedFileURL.path,
            savedAt: savedAt,
            configurationFingerprint: configuration.reviewFingerprint,
            decisions: savedDecisions,
            approvals: approvals,
            focusGroupKey: focusGroupKey
        )
    }
}
