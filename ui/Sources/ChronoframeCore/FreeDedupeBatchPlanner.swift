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
        limit: Int,
        onPlannerRun: (() -> Void)? = nil
    ) -> FreeDedupeBatch? {
        // 1. The person's full reviewed plan.
        onPlannerRun?()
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

        // 3 and 4. Search over how many groups of `ordered` to take. Forcing
        // Keep is not monotone (pair Keep-wins can carry a Keep into another
        // group and un-skip a group the all-Delete rail skipped), so a prefix
        // is accepted only if it fits and deletes nothing the full plan does
        // not. Each probe is one planner run, so the search starts from the
        // prefix the full plan's own per-group counts predict and, only if that
        // fails, gallops down then bisects: one run in the common case, about
        // log2(N) at worst, instead of one per group. `lo` always passed both
        // checks, `hi` always failed (the whole list is the full plan, which
        // exceeds the limit).
        var forced = ForcedKeepDecisions(decisions: decisions, groups: ordered.map { $0.members.map(\.path) })
        var deletesPerGroup: [UUID: Int] = [:]
        for item in full.items { deletesPerGroup[item.owningClusterID, default: 0] += 1 }
        var estimate = 0
        var running = 0
        for cluster in ordered {
            running += deletesPerGroup[cluster.id, default: 0]
            guard running <= limit else { break }
            estimate += 1
        }

        var accepted: DeduplicationPlan?
        var lo = 0
        var hi = ordered.count
        func probe(_ prefixLength: Int) -> Bool {
            forced.select(prefixLength)
            onPlannerRun?()
            let candidate = DeduplicationPlanner.plan(
                decisions: forced.decisions,
                clusters: reviewedClusters,
                configuration: configuration,
                snapshot: snapshot,
                fanoutProtectedPaths: fanoutProtectedPaths
            )
            let withinFullPlan = candidate.items.allSatisfy { item in
                fullIdentities[item.path] == item.expectedIdentity
            }
            guard candidate.count <= limit, withinFullPlan else { return false }
            accepted = candidate
            return true
        }

        let first = min(max(estimate, 1), hi - 1)
        if first >= 1 {
            if probe(first) {
                // The full plan's own count for the next group already
                // overshoots the limit, so a larger prefix is not worth
                // another full planner run to look for.
                lo = first
                hi = first + 1
            } else {
                hi = first
                var step = 1
                while hi > 1 {
                    let next = max(hi - step, 1)
                    if probe(next) { lo = next; break } else { hi = next; step *= 2 }
                }
            }
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if probe(mid) { lo = mid } else { hi = mid }
            }
        }
        let selectedOrder = ordered.prefix(lo).map(\.id)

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

/// The decisions with every group after the first `selectedCount` forced to
/// Keep. Moving the prefix only touches the paths of the groups it crosses,
/// so a probe does not rebuild the whole dictionary. A path listed by several
/// groups stays Keep while any unselected group still lists it.
private struct ForcedKeepDecisions {
    private let original: [String: DedupeDecision]
    private let groups: [[String]]
    private var unselectedGroupsListing: [String: Int] = [:]
    private var selectedCount = 0
    private(set) var decisions: DedupeDecisions

    init(decisions: DedupeDecisions, groups: [[String]]) {
        original = decisions.byPath
        self.groups = groups
        self.decisions = decisions
        for path in groups.joined() {
            unselectedGroupsListing[path, default: 0] += 1
            self.decisions.byPath[path] = .keep
        }
    }

    mutating func select(_ count: Int) {
        while selectedCount < count {
            for path in groups[selectedCount] {
                let remaining = (unselectedGroupsListing[path] ?? 1) - 1
                unselectedGroupsListing[path] = remaining
                if remaining == 0 { decisions.byPath[path] = original[path] }
            }
            selectedCount += 1
        }
        while selectedCount > count {
            selectedCount -= 1
            for path in groups[selectedCount] {
                unselectedGroupsListing[path, default: 0] += 1
                decisions.byPath[path] = .keep
            }
        }
    }
}
