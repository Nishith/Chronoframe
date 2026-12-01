import Foundation

/// A whole-group slice of a reviewed removal plan that fits the free dedupe
/// allowance. `plan` is always a `DeduplicationPlanner.plan` result.
public struct FreeDedupeBatch: Sendable {
    public let plan: DeduplicationPlan
    public let includedClusterIDs: [UUID]
    /// `fullPlan.count − plan.count`.
    public let deferredFileCount: Int
}

/// Chooses which reviewed groups can be removed free, then asks the planner
/// for the plan with every other group forced to Keep. Items are never
/// filtered or assembled by hand, so pair, sidecar and edited-variant rules
/// all still apply.
public enum FreeDedupeBatchPlanner {
    public static func batch(
        decisions: DedupeDecisions,
        reviewedClusters: [DuplicateCluster],
        configuration: DeduplicateConfiguration,
        snapshot: DeduplicateScanSnapshot,
        fanoutProtectedPaths: Set<String>,
        limit: Int
    ) -> FreeDedupeBatch? {
        // 1. The person's full reviewed plan.
        let full = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: reviewedClusters,
            configuration: configuration,
            snapshot: snapshot,
            fanoutProtectedPaths: fanoutProtectedPaths
        )
        guard limit > 0, full.count > limit else { return nil }
        let fullIdentities = Dictionary(
            full.items.map { ($0.path, $0.expectedIdentity) },
            uniquingKeysWith: { first, _ in first }
        )

        // 2. Identical groups first, then nearly identical, then the rest;
        // review order is kept within a lane.
        let lanes = reviewedClusters.map { DeduplicateReviewLane.lane(for: $0, snapshot: snapshot) }
        var ordered: [DuplicateCluster] = []
        for lane in [DeduplicateReviewLane.identical, .nearlyIdentical, .lookAtEach] {
            for (index, cluster) in reviewedClusters.enumerated() where lanes[index] == lane {
                ordered.append(cluster)
            }
        }

        // 3 and 4. Grow the selection one group at a time. Forcing Keep is not
        // monotone (pair Keep-wins can carry a Keep into another group and
        // un-skip a group the all-Delete rail skipped), so a candidate is
        // accepted only if it fits and deletes nothing the full plan does not.
        var selected: Set<UUID> = []
        var selectedOrder: [UUID] = []
        var accepted: DeduplicationPlan?
        for cluster in ordered {
            var trial = selected
            trial.insert(cluster.id)

            var candidateDecisions = decisions
            var byPath = decisions.byPath
            for other in reviewedClusters where !trial.contains(other.id) {
                for member in other.members {
                    byPath[member.path] = .keep
                }
            }
            candidateDecisions.byPath = byPath

            let candidate = DeduplicationPlanner.plan(
                decisions: candidateDecisions,
                clusters: reviewedClusters,
                configuration: configuration,
                snapshot: snapshot,
                fanoutProtectedPaths: fanoutProtectedPaths
            )
            let withinFullPlan = candidate.items.allSatisfy { item in
                fullIdentities[item.path] == item.expectedIdentity
            }
            guard candidate.count <= limit, withinFullPlan else { break }

            accepted = candidate
            selected = trial
            selectedOrder.append(cluster.id)
        }

        // 5.
        guard let plan = accepted, !plan.items.isEmpty else { return nil }
        let owners = Set(plan.items.map(\.owningClusterID))
        return FreeDedupeBatch(
            plan: plan,
            includedClusterIDs: selectedOrder.filter { owners.contains($0) },
            deferredFileCount: full.count - plan.count
        )
    }
}
